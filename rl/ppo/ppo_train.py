"""One PPO update on a chunk of self-play: advantages from the critic, the clipped actor step, the critic step.

The actor is the play net (:class:`QNetwork`, one score per legal action, the shipped ``tichu_q_ppo4`` to start).
Its scores in points divided by the temperature are the logits of the softmax Dart draws the moves from
(``headless --policy-temperature``), so ``--temperature`` here must be the one the chunk was played with.

The call actors (:mod:`rl.ppo.call_actor`, optional: Tichu and Grand Tichu) learn from the same advantages: a
Tichu call sits in the seat's sequence before the play it comes with, a Grand Tichu call first.

Advantages: per seat and round, the lambda-return over the seat's own decisions, ending at the round's result
(us minus them, call bonuses included), minus the critic's value of the decision; standardised per chunk.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING, cast

import torch

from rl.common.qnet import QNetwork, gather_batch_indices
from rl.ppo.call_actor import CallActor, call_log_probs
from rl.ppo.critic import critic_loss, outputs, values
from rl.ppo.deep_net import POINTS, DeepPlayNet
from rl.ppo.holders import holder_loss
from rl.ppo.magnet import kl_to, magnet_log_probs
from rl.ppo.match_value import match_returns, match_value, totals_before
from rl.ppo.ppo_data import CALL, GRAND, PLAY, SCHUPF
from rl.ppo.schupf_actor import schupf_log_probs

if TYPE_CHECKING:
    from torch import nn

    from rl.ppo.ppo_data import PpoRows
    from rl.value.value_transformer import CardTransformer

type PlayNet = QNetwork | DeepPlayNet

SCALE = 100.0  # points per unit of the play net's output (its target_std)
EVAL_CHUNK = 65536  # actions a plain net scores at once
DECISION_CHUNK = 4096  # decisions at once outside the training
MAX_ROUNDS = 1000  # rounds of a match, for a sort key
MAX_DECISIONS = 1000  # decisions of a seat in a round, likewise
CALL_REACH = 3  # with only calls learning: the later decisions whose values a call's return reads


@dataclass(frozen=True)
class PpoConfig:
    """The update's settings."""

    temperature: float = 10.0  # points per logit
    lam: float = 0.95
    clip: float = 0.2
    entropy: float = 0.01
    epochs: int = 2
    batch: int = 512  # decisions per minibatch
    critic_batch: int = 256
    schupf_lam: float = 0.9  # the critic misjudges passes: lean on the result
    critic_fraction: float = 1.0  # share of a chunk's decisions the critic trains on
    max_grad_norm: float = 1.0
    target_kl: float = 0.03  # stop the epochs early past this mean KL
    call_epochs: int = 4
    call_batch: int = 1024
    holders: float = 0.0  # weight of the holder task (:mod:`rl.ppo.holders`)
    magnet: float = 0.0  # weight of the pull towards the magnet (:mod:`rl.ppo.magnet`)
    magnet_uniform: float = 0.2  # share of uniform play mixed into the magnet


def lambda_returns(rows: PpoRows, value: torch.Tensor, lam: float, end: torch.Tensor | None = None) -> torch.Tensor:
    """Each decision's lambda-return over its seat's later decisions in the round, ending at ``end`` (``rows.z``)."""
    key = (rows.match * MAX_ROUNDS + rows.round) * 4 + rows.seat
    order = torch.argsort(key * MAX_DECISIONS + rows.number)
    k, z, v = key[order], (rows.z if end is None else end)[order], value[order]
    n = len(k)
    last = torch.ones(n, dtype=torch.bool, device=k.device)
    last[:-1] = k[1:] != k[:-1]
    ends = torch.nonzero(last).squeeze(1)
    idx = torch.arange(n, device=k.device)
    dist = ends[torch.searchsorted(ends, idx)] - idx  # decisions until the seat's last in the round
    g = z.clone()
    for d in range(1, int(dist.max()) + 1 if n else 1):
        at = torch.nonzero(dist == d).squeeze(1)
        g[at] = (1 - lam) * v[at + 1] + lam * g[at + 1]
    out = torch.empty_like(g)
    out[order] = g
    return out


def action_logits(
    actor: PlayNet, rows: PpoRows, idx: torch.Tensor, temperature: float, trunk: torch.Tensor | None = None
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """Return the logits of every action of the decisions ``idx``, each action's decision and each decision's first.

    Logits, decisions (``0 .. len(idx)``) and firsts are as :func:`rl.common.qnet.gather_batch_indices` lays the
    actions out. ``trunk``: a deep net's trunk outputs for ``idx``, when the caller has them.
    """
    act, group, offset = gather_batch_indices(idx, rows.starts)
    if isinstance(actor, DeepPlayNet):
        h = actor.trunk(rows, idx) if trunk is None else trunk
        return actor.scores_of(h, rows, idx) * (POINTS / temperature), group, offset
    st = rows.s[idx].float()
    out = torch.cat(
        [
            cast(
                "torch.Tensor",
                actor(torch.cat([st[group[i : i + EVAL_CHUNK]], rows.a[act[i : i + EVAL_CHUNK]].float()], 1)),
            )
            for i in range(0, act.numel(), EVAL_CHUNK)
        ]
    ).squeeze(-1)
    return out * (SCALE / temperature), group, offset


def log_softmax(z: torch.Tensor, group: torch.Tensor, k: int) -> torch.Tensor:
    """Return each action's log-probability in the softmax over its decision (``group``, ``k`` decisions)."""
    top = torch.full((k,), float("-inf"), device=z.device).scatter_reduce(0, group, z.detach(), reduce="amax")
    lse = torch.zeros(k, device=z.device).scatter_add_(0, group, (z - top[group]).exp()).log() + top
    return z - lse[group]


def log_probs(
    actor: PlayNet, rows: PpoRows, idx: torch.Tensor, temperature: float
) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the log-probability of each decision's drawn action and each decision's entropy."""
    z, group, offset = action_logits(actor, rows, idx, temperature)
    k = int(idx.numel())
    logp = log_softmax(z, group, k)
    entropy = -torch.zeros(k, device=z.device).scatter_add(0, group, logp.exp() * logp)
    return logp[offset + rows.chosen[idx]], entropy


@dataclass
class Stats:
    """What an update did, for the log."""

    adv_std: float = 0.0
    value_rmse: float = 0.0
    entropy: float = 0.0
    kl: float = 0.0
    clipped: float = 0.0
    epochs: int = 0
    critic_loss: float = 0.0
    call_rate: float = 0.0  # share of the Tichu call decisions that called
    call_kl: float = 0.0
    call_entropy: float = 0.0
    call_epochs: int = 0
    grand_rate: float = 0.0  # share of the Grand Tichu decisions that called
    grand_kl: float = 0.0
    grand_entropy: float = 0.0
    grand_epochs: int = 0
    schupf_kl: float = 0.0
    schupf_entropy: float = 0.0  # of the three draws together
    schupf_epochs: int = 0
    holder_nll: float = 0.0  # of the holder task, per unseen card
    magnet_kl: float = 0.0  # KL(actor || magnet)


@dataclass
class Learner:
    """The nets that learn and their optimizers."""

    actor: PlayNet
    actor_opt: torch.optim.Optimizer
    critic: CardTransformer
    critic_opt: torch.optim.Optimizer
    scale: float  # points per unit of the critic's difference outputs
    call_actor: CallActor | None = None
    call_opt: torch.optim.Optimizer | None = None
    grand_actor: CallActor | None = None
    grand_opt: torch.optim.Optimizer | None = None
    schupf_actor: QNetwork | None = None
    schupf_opt: torch.optim.Optimizer | None = None
    holder_head: nn.Linear | None = None
    holder_opt: torch.optim.Optimizer | None = None
    magnet: PlayNet | None = None  # the earlier actor the policy is pulled towards
    win: torch.Tensor | None = None  # P(win) by match totals: the reward is the match, not the round's points


def _all_log_probs(actor: PlayNet, rows: PpoRows, temperature: float) -> torch.Tensor:
    """Return the log-probability of every play's drawn action, in the order of ``rows.plays`` (no gradient)."""
    plays = rows.plays
    with torch.no_grad():
        return torch.cat(
            [
                log_probs(actor, rows, plays[i : i + DECISION_CHUNK], temperature)[0]
                for i in range(0, plays.numel(), DECISION_CHUNK)
            ]
        )


def call_decisions(rows: PpoRows) -> torch.Tensor:
    """Return the calls and the :data:`CALL_REACH` decisions of the same seat after each."""
    key = (rows.match * MAX_ROUNDS + rows.round) * 4 + rows.seat
    order = torch.argsort(key * MAX_DECISIONS + rows.number)
    k, call = key[order], rows.kind[order] != PLAY
    near = call.clone()
    for d in range(1, CALL_REACH + 1):
        near[d:] |= call[:-d] & (k[d:] == k[:-d])
    return order[near]


def advantages(learner: Learner, rows: PpoRows, cfg: PpoConfig, stats: Stats) -> torch.Tensor:
    """Return the standardised advantages of every decision (and note their spread in ``stats``).

    When only the calls learn (no ``epochs``), only their advantages count: the critic then values the decisions
    near them alone, and the result stands in for the value of the others.
    """
    wanted = call_decisions(rows) if cfg.epochs == 0 else None
    if learner.win is None:
        value, end = values(learner.critic, learner.scale, rows, wanted), rows.z
    else:
        context = (rows.calls, rows.first_now, *totals_before(rows))
        value = match_value(learner.win, outputs(learner.critic, rows, wanted), learner.scale, context)
        end = match_returns(learner.win, rows)
    counted = torch.arange(rows.decisions, device=value.device)
    if wanted is not None:
        value = end.clone().index_copy_(0, wanted, value[wanted])
        counted = rows.call_rows
    adv = lambda_returns(rows, value, cfg.lam, end) - value
    of = adv[counted]
    stats.adv_std = float(of.std())
    stats.value_rmse = float((end - value)[counted].pow(2).mean().sqrt())
    out = (adv - of.mean()) / (of.std() + 1e-8)
    passes = rows.call_rows[rows.calls_of(SCHUPF)]
    if learner.schupf_actor is not None and passes.numel():
        of = (lambda_returns(rows, value, cfg.schupf_lam, end) - value)[passes]
        out[passes] = (of - of.mean()) / (of.std() + 1e-8)
    return out


def _magnet(learner: Learner, rows: PpoRows, cfg: PpoConfig) -> torch.Tensor | None:
    """Return the magnet's log-probability of every action (None without a magnet)."""
    net = learner.magnet
    if net is None or cfg.magnet <= 0:
        return None

    def log_probs_of(idx: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        z, group, _ = action_logits(net, rows, idx, cfg.temperature)
        return log_softmax(z, group, int(idx.numel())), group

    return magnet_log_probs(log_probs_of, rows, cfg.magnet_uniform)


@dataclass(frozen=True)
class ActorTargets:
    """What an actor epoch compares with, fixed before the update."""

    adv: torch.Tensor  # every decision's advantage
    old: torch.Tensor  # every decision's log-probability of the drawn action
    magnet: torch.Tensor | None = None  # the magnet's log-probability of every action


def _play_loss(
    actor: PlayNet, rows: PpoRows, idx: torch.Tensor, targets: ActorTargets, cfg: PpoConfig
) -> tuple[torch.Tensor, Stats]:
    """Return the clipped PPO loss of the plays ``idx`` with its entropy bonus and magnet, and what to log.

    A deep net's own tasks (``cfg.holders``) join the loss too.
    """
    k = int(idx.numel())
    trunk = actor.trunk(rows, idx) if isinstance(actor, DeepPlayNet) else None
    z, group, offset = action_logits(actor, rows, idx, cfg.temperature, trunk)
    every = log_softmax(z, group, k)
    logp = every[offset + rows.chosen[idx]]
    entropy = -torch.zeros(k, device=z.device).scatter_add(0, group, every.exp() * every).mean()
    ratio = (logp - targets.old[idx]).exp()
    adv = targets.adv[idx]
    loss = -torch.min(ratio * adv, ratio.clamp(1 - cfg.clip, 1 + cfg.clip) * adv).mean() - cfg.entropy * entropy
    stats = Stats(
        kl=float((targets.old[idx] - logp).mean().detach()),
        clipped=float(((ratio - 1).abs() > cfg.clip).float().mean()),
        entropy=float(entropy.detach()),
    )
    if targets.magnet is not None:
        pull = kl_to(every, targets.magnet[gather_batch_indices(idx, rows.starts)[0]], group, k).mean()
        stats.magnet_kl = float(pull.detach())
        loss += cfg.magnet * pull
    if isinstance(actor, DeepPlayNet) and trunk is not None and cfg.holders > 0:
        holders, outcome = actor.task_losses(trunk, rows, idx)
        stats.holder_nll = float(holders.detach())
        loss += cfg.holders * (holders + outcome)
    return loss, stats


def _actor_epoch(learner: Learner, rows: PpoRows, targets: ActorTargets, cfg: PpoConfig) -> Stats:
    """Run one pass of clipped PPO minibatches over the plays; return its mean KL, clip share, entropy and tasks."""
    actor, opt = learner.actor, learner.actor_opt
    plays = rows.plays
    order = plays[torch.randperm(plays.numel(), device=plays.device)]
    logged: list[Stats] = []
    for i in range(0, order.numel(), cfg.batch):
        idx = order[i : i + cfg.batch]
        loss, stats = _play_loss(actor, rows, idx, targets, cfg)
        opt.zero_grad(set_to_none=True)
        if learner.holder_head is not None and learner.holder_opt is not None and isinstance(actor, QNetwork):
            task = holder_loss(actor, learner.holder_head, rows, idx)
            stats.holder_nll = float(task.detach())
            learner.holder_opt.zero_grad(set_to_none=True)
            (loss + cfg.holders * task).backward()
            learner.holder_opt.step()
        else:
            loss.backward()
        torch.nn.utils.clip_grad_norm_(actor.parameters(), cfg.max_grad_norm, error_if_nonfinite=True)
        opt.step()
        logged.append(stats)
    n = len(logged)
    return Stats(
        kl=sum(s.kl for s in logged) / n,
        clipped=sum(s.clipped for s in logged) / n,
        entropy=sum(s.entropy for s in logged) / n,
        holder_nll=sum(s.holder_nll for s in logged) / n,
        magnet_kl=sum(s.magnet_kl for s in logged) / n,
    )


def _call_log_probs(
    actor: CallActor | QNetwork, rows: PpoRows, calls: torch.Tensor
) -> tuple[torch.Tensor, torch.Tensor]:
    """Return the log-probabilities and entropies of the calls or, for a schupf net, of the passes ``calls``."""
    if isinstance(actor, CallActor):
        return call_log_probs(actor, rows, calls)
    return schupf_log_probs(actor, rows, calls)


def _call_epoch(
    learning: tuple[CallActor | QNetwork, torch.optim.Optimizer],
    rows: PpoRows,
    calls: torch.Tensor,
    adv_old: tuple[torch.Tensor, torch.Tensor],
    cfg: PpoConfig,
) -> tuple[float, float]:
    """Run one pass of clipped PPO over ``calls`` (positions in ``rows.call_rows``); return its mean KL and entropy.

    ``adv_old``: every decision's advantage, and each of ``calls``' log-probability before the update.
    """
    actor, opt = learning
    adv, old = adv_old
    order = torch.randperm(calls.numel(), device=calls.device)
    kls: list[float] = []
    ents: list[float] = []
    for i in range(0, order.numel(), cfg.call_batch):
        idx = order[i : i + cfg.call_batch]
        a = adv[rows.call_rows[calls[idx]]]
        logp, entropy = _call_log_probs(actor, rows, calls[idx])
        ratio = (logp - old[idx]).exp()
        policy = -torch.min(ratio * a, ratio.clamp(1 - cfg.clip, 1 + cfg.clip) * a).mean()
        opt.zero_grad(set_to_none=True)
        (policy - cfg.entropy * entropy.mean()).backward()
        torch.nn.utils.clip_grad_norm_(actor.parameters(), cfg.max_grad_norm, error_if_nonfinite=True)
        opt.step()
        with torch.no_grad():
            kls.append(float((old[idx] - logp).mean()))
            ents.append(float(entropy.mean()))
    return sum(kls) / len(kls), sum(ents) / len(ents)


def _update_call_actor(
    learning: tuple[CallActor | QNetwork, torch.optim.Optimizer],
    rows: PpoRows,
    kind: int,
    adv: torch.Tensor,
    cfg: PpoConfig,
) -> tuple[float, float, float, int]:
    """Run PPO epochs of the actor in ``learning`` (with its optimizer) on the calls of ``kind``.

    Return the share that called, the last epoch's KL and entropy, and the epochs run.
    """
    actor = learning[0]
    calls = rows.calls_of(kind)
    if calls.numel() == 0:
        return 0.0, 0.0, 0.0, 0
    rate = float((rows.chosen[rows.call_rows[calls]] == 1).float().mean())
    with torch.no_grad():
        old = _call_log_probs(actor, rows, calls)[0]
    kl = entropy = 0.0
    epochs = 0
    for epoch in range(cfg.call_epochs):
        kl, entropy = _call_epoch(learning, rows, calls, (adv, old), cfg)
        epochs = epoch + 1
        if kl > cfg.target_kl:
            break
    return rate, kl, entropy, epochs


def _update_calls(learner: Learner, rows: PpoRows, adv: torch.Tensor, cfg: PpoConfig, stats: Stats) -> None:
    """Run the call and schupf actors' PPO epochs (none for an actor the learner lacks or a kind without decisions)."""
    if learner.call_actor is not None and learner.call_opt is not None:
        stats.call_rate, stats.call_kl, stats.call_entropy, stats.call_epochs = _update_call_actor(
            (learner.call_actor, learner.call_opt), rows, CALL, adv, cfg
        )
    if learner.grand_actor is not None and learner.grand_opt is not None:
        stats.grand_rate, stats.grand_kl, stats.grand_entropy, stats.grand_epochs = _update_call_actor(
            (learner.grand_actor, learner.grand_opt), rows, GRAND, adv, cfg
        )
    if learner.schupf_actor is not None and learner.schupf_opt is not None:
        _, stats.schupf_kl, stats.schupf_entropy, stats.schupf_epochs = _update_call_actor(
            (learner.schupf_actor, learner.schupf_opt), rows, SCHUPF, adv, cfg
        )


def critic_pass(learner: Learner, rows: PpoRows, batch: int, fraction: float = 1.0) -> float:
    """Fit the critic one pass on a random ``fraction`` of the chunk's outcomes; return the mean loss."""
    critic, opt = learner.critic, learner.critic_opt
    critic.train()
    order = torch.randperm(rows.decisions, device=rows.s.device)[: max(batch, round(fraction * rows.decisions))]
    losses = []
    for i in range(0, order.numel(), batch):
        loss = critic_loss(critic, learner.scale, rows, order[i : i + batch])
        opt.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(critic.parameters(), 1.0, error_if_nonfinite=True)
        opt.step()
        losses.append(float(loss.detach()))
    critic.eval()
    return sum(losses) / len(losses)


def update(learner: Learner, rows: PpoRows, cfg: PpoConfig) -> Stats:
    """Run one PPO update of the actor on ``rows``, then one pass of the critic."""
    stats = Stats()
    adv = advantages(learner, rows, cfg, stats)
    learner.actor.eval()
    old = torch.zeros(rows.decisions, device=rows.s.device)
    old[rows.plays] = _all_log_probs(learner.actor, rows, cfg.temperature)
    targets = ActorTargets(adv, old, _magnet(learner, rows, cfg))
    learner.actor.train()
    for epoch in range(cfg.epochs):
        epoch_stats = _actor_epoch(learner, rows, targets, cfg)
        stats.epochs = epoch + 1
        stats.kl, stats.clipped, stats.entropy = epoch_stats.kl, epoch_stats.clipped, epoch_stats.entropy
        stats.holder_nll, stats.magnet_kl = epoch_stats.holder_nll, epoch_stats.magnet_kl
        if stats.kl > cfg.target_kl:
            break
    learner.actor.eval()
    _update_calls(learner, rows, adv, cfg, stats)
    stats.critic_loss = critic_pass(learner, rows, cfg.critic_batch, cfg.critic_fraction)
    return stats


def chosen_probability(actor: PlayNet, rows: PpoRows, temperature: float) -> float:
    """Return the mean probability of the drawn action under ``actor`` (a sanity check of the temperature)."""
    return float(_all_log_probs(actor, rows, temperature).exp().mean())
