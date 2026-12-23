// Bridge between the app's headless runner and the bot of Tate-kwon94/tichu.
//
// ExternalAi (lib/headless/external_ai.dart) has the protocol. Run with the
// bot's checkout as the working directory, which tool/external/setup.sh
// prepares:
//
//   node tool/external/tate_kwon94_bridge.js --level=3
//
// The bridge keeps the round in the bot's engine and asks the bot as its own
// server does (`botAct` in server/rooms.js, bot levels "super3" and "super4":
// one net, 950 or 3800 ms of search per play).
'use strict';

const path = require('path');
const readline = require('readline');

const load = (name) => require(path.resolve('shared', name));
const weights = (name) => path.resolve('shared', name);
const core = load('tichu-core.js');
const rules = load('bots.js');
const declare = load('declare.js').load(weights('weights-declare.json'));
const net = load('hybrid-bot.js').create(weights('weights-super3.json'));

const level = (process.argv[2] || '').replace('--level=', '');
if (level !== '3' && level !== '4') throw new Error('--level must be 3 or 4');
const strongest = level === '4';
const exchange = load('exchange-infer.js').create(
  require(weights(strongest ? 'weights-exchange4.json' : 'weights-exchange3.json')));

// The app's card numbers: suit * 13 + rank - 2, then the specials.
const cards = core.SUITS.flatMap((suit) =>
  Object.values(core.RANK_CHARS).map((rank) => suit + rank)).concat('MJ', 'DG', 'PH', 'DR');
const numbers = new Map(cards.map((card, i) => [card, i]));
const HISTORY = 24; // plays the server remembers

let game;
let history;
let bank; // thinking time saved in this round

function apply(action) {
  const result = game.apply(action);
  if (!result.ok) throw new Error(`the bot's engine refuses ${JSON.stringify(action)}: ${JSON.stringify(result)}`);
}

function startRound(hands) {
  game = new core.Game({ seed: 1 });
  const dealt = hands.map((hand) => hand.map((card) => cards[card]));
  game.hands = dealt.map((hand) => core.sortHand(hand.slice(0, 8)));
  game._restDeck = dealt.flatMap((hand) => hand.slice(8));
  history = [];
  bank = { ms: 0 };
}

// The app gives the lead after a Dog by its own rule (see RULES.md).
function toLead(seat) {
  if (game.phase === 'play' && !game.currentCombo) game.turnSeat = game.leaderSeat = seat;
}

function remember(entry) {
  history = [...history, entry].slice(-HISTORY);
}

function played(seat, req) {
  toLead(seat);
  apply({ type: 'play_cards', seat, cards: req.cards.map((card) => cards[card]), wish: req.wish });
  // After the round's last play the engine names no combination, nor is one needed.
  const { kind, combo } = game.lastAction;
  if (combo) remember({ s: seat, t: combo.type, r: combo.rank, l: combo.length });
  else if (kind === 'dog') remember({ s: seat, t: 'dog', r: 0, l: 1 });
}

// The bot's engine asks only while both opponents play; else the one still in gets the trick.
function dragonTo(seat) {
  if (game.phase === 'dragon') return rules.botDragon(game, seat);
  const opponents = [(seat + 1) % 4, (seat + 3) % 4];
  return opponents.find((s) => !game.finished.includes(s)) ?? opponents[0];
}

function gaveDragon(seat, to) {
  if (game.phase === 'dragon') apply({ type: 'give_dragon', seat, toSeat: to });
}

function checkMirror(seat, req) {
  const top = game.currentCombo ? game.trick[game.trick.length - 1].cards.map((card) => numbers.get(card)) : [];
  const trick = req.trick[0] === numbers.get('DG') ? [] : req.trick; // the Dog leaves the lead open
  const key = (at, on, wish) => JSON.stringify([at, [...on].sort((a, b) => a - b), wish]);
  const [app, bot] = [key(seat, trick, req.wish), key(game.turnSeat, top, game.wish)];
  if (app !== bot) throw new Error(`mirror diverged: app ${app}, bot ${bot}`);
}

const partnerCalled = (seat) => game.tichu[core.partnerOf(seat)] > 0;

function choosePlay(seat) {
  const time = strongest
    ? { budgetMs: 3800, repCap: 1e9,
        tm: { bank, checkAt: 0.35, stopShare: 0.90, stopMargin: 0.55, maxExtra: 0, hardCap: 5000 } }
    : { budgetMs: 950, repCap: 2000 };
  let action = net.decidePuct(game, seat, history, { c: 1.0, ...time });
  for (const guard of [rules.guardPartnerTichu, rules.guardDragonSingle, rules.guardPhoenixSingle]) {
    action = guard(game, seat, action);
  }
  if (action.type === 'pass_turn') return { pass: true };
  return { cards: action.cards.map((card) => numbers.get(card)), wish: action.wish ?? null };
}

function decide(seat, req) {
  switch (req.kind) {
    case 'grand':
      return { call: !partnerCalled(seat) && declare.grand(game.hands[seat]) };
    case 'schupf': {
      const give = exchange.give(game, seat) || rules.botExchange(game, seat, { keepSpecials: true });
      const [left, partner, right] = [1, 2, 3].map((step) => numbers.get(give[(seat + step) % 4]));
      return { left, partner, right };
    }
    case 'tichu':
      return { call: !game.playedFirst[seat] && !partnerCalled(seat) && declare.tichu(game.hands[seat]) };
    case 'play':
      toLead(seat);
      checkMirror(seat, req);
      return choosePlay(seat);
    case 'dragon':
      return { to: dragonTo(seat) };
    default:
      throw new Error(`unknown decision ${req.kind}`);
  }
}

function handle(req) {
  const { op, seat } = req;
  switch (op) {
    case 'round': startRound(req.hands); break;
    case 'decide': return decide(seat, req);
    case 'grand': apply({ type: 'call_grand', seat, call: req.call }); break;
    case 'tichu': apply({ type: 'call_tichu', seat }); break;
    case 'schupf':
      apply({ type: 'submit_exchange', seat,
              give: { [(seat + 1) % 4]: cards[req.left], [(seat + 2) % 4]: cards[req.partner],
                      [(seat + 3) % 4]: cards[req.right] } });
      break;
    case 'play': played(seat, req); break;
    case 'pass':
      apply({ type: 'pass_turn', seat });
      remember({ s: seat, t: 'pass', r: 0, l: 0 });
      break;
    case 'dragon': gaveDragon(seat, req.to); break;
    default: throw new Error(`unknown op ${op}`);
  }
  return {};
}

const answers = process.stdout;
console.log = console.error; // stdout carries the answers only
readline.createInterface({ input: process.stdin }).on('line', (line) => {
  let answer;
  try {
    answer = handle(JSON.parse(line));
  } catch (error) {
    // The runner abandons the game and reports why.
    answer = { error: error.message };
  }
  answers.write(`${JSON.stringify(answer)}\n`);
});
