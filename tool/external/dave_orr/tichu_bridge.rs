//! Bridge between the Tichu app's headless runner (`ExternalAi` in
//! lib/headless/external_ai.dart, which has the protocol) and a bot of
//! dave-orr/Tichu-ai. `tool/external/setup.sh` copies this file into that
//! project's `examples/` and builds it there.
//!
//! The bridge keeps the game in this engine, fed with the app's deals and
//! every action the app applied; the bot decides from `state.view(seat)`,
//! as in its own arena. Seats are the app's: play passes to seat + 1, as
//! in this engine's default counter-clockwise order, so the app's "left"
//! (seat + 1) is this engine's `right`.
//!
//! Bombs are played only on one's own turn, as the app's bots do (this
//! engine's bomb windows out of turn are never opened), and Small Tichu is
//! offered before each of the bot's own turns.

use std::io::{self, BufRead, Write};

use serde_json::{json, Value};
use tichu_engine::bot::Bot;
use tichu_engine::bots::by_name;
use tichu_engine::engine::{Action, GameState, Pending};
use tichu_engine::types::{Card, Combo, PassInfo, Phase, Seat, Settings, TichuCall, MAH_JONG};

struct Bridge {
    bot_name: String,
    game: String,
    state: GameState,
    bots: Vec<Box<dyn Bot>>,
    passes: Vec<(Seat, PassInfo)>,
}

type Answer = Result<Value, String>;

fn card(v: &Value) -> Result<Card, String> {
    let i = v.as_u64().ok_or_else(|| format!("not a card: {v}"))? as usize;
    if i >= 56 {
        return Err(format!("card {i} out of range"));
    }
    Ok(Card::from_index(i))
}

fn cards(v: &Value) -> Result<Vec<Card>, String> {
    v.as_array().ok_or("cards must be a list")?.iter().map(card).collect()
}

fn seat(req: &Value) -> Result<Seat, String> {
    match req["seat"].as_u64() {
        Some(s) if s < 4 => Ok(s as Seat),
        _ => Err(format!("bad seat in {req}")),
    }
}

fn sorted_indices(cards: &[Card]) -> Vec<usize> {
    let mut v: Vec<usize> = cards.iter().map(|c| c.index()).collect();
    v.sort_unstable();
    v
}

/// The legal plays as the app reads them. A Phoenix can make one set of
/// cards two plays here (K K 5 5 + Phoenix as K K K 5 5 or 5 5 5 K K); the
/// app always takes the higher one, so only that one is kept.
fn app_readings(plays: Vec<Combo>) -> Vec<Combo> {
    let mut kept: Vec<Combo> = Vec::with_capacity(plays.len());
    for c in plays {
        let same = |k: &&mut Combo| k.kind == c.kind && sorted_indices(&k.cards) == sorted_indices(&c.cards);
        match kept.iter_mut().find(same) {
            Some(k) if c.rank > k.rank => *k = c,
            Some(_) => {}
            None => kept.push(c),
        }
    }
    kept
}

/// The seed for a game's bots, from its id (the same in both seatings of
/// a duplicate deal).
fn seed_of(game: &str) -> u64 {
    game.bytes().fold(0xcbf29ce484222325u64, |h, b| (h ^ b as u64).wrapping_mul(0x100000001b3))
}

impl Bridge {
    fn new(bot_name: String) -> Result<Self, String> {
        let mut bridge = Bridge {
            bot_name,
            game: String::new(),
            state: GameState::new(Settings::default()),
            bots: vec![],
            passes: vec![],
        };
        bridge.new_bots(0)?;
        Ok(bridge)
    }

    fn new_bots(&mut self, seed: u64) -> Result<(), String> {
        self.bots = (0..4)
            .map(|s| by_name(&self.bot_name, seed.wrapping_add(s)).ok_or(format!("unknown bot {}", self.bot_name)))
            .collect::<Result<_, _>>()?;
        Ok(())
    }

    fn apply(&mut self, action: Action) -> Result<(), String> {
        self.state.apply(&action).map_err(|e| format!("{action:?} refused: {e:?}"))
    }

    /// Award a finished trick (nobody bombs out of turn).
    fn settle(&mut self) -> Result<(), String> {
        while let Pending::TrickCountdown(_) = self.state.pending() {
            self.apply(Action::ResolveTrick)?;
        }
        Ok(())
    }

    fn expect_turn(&mut self, seat: Seat) -> Result<(), String> {
        self.settle()?;
        match self.state.pending() {
            Pending::Turn(s) if s == seat => Ok(()),
            other => Err(format!("seat {seat} acts, but this engine waits for {other:?}")),
        }
    }

    fn handle(&mut self, req: &Value) -> Answer {
        match req["op"].as_str().unwrap_or("") {
            "round" => self.round(req),
            "grand" => {
                let call = req["call"].as_bool().ok_or("grand needs call")?;
                self.apply(Action::GrandTichu { seat: seat(req)?, call })?;
                Ok(json!({}))
            }
            "tichu" => {
                let s = seat(req)?;
                if self.state.can_call_small_tichu(s) {
                    self.apply(Action::SmallTichu { seat: s })?;
                } else {
                    // The app allows the call earlier (before the exchange)
                    // or after someone went out: note it, as the score does.
                    self.state.players[s].tichu = TichuCall::Small;
                }
                Ok(json!({}))
            }
            "schupf" => {
                let s = seat(req)?;
                // The app's left is seat + 1, this engine's right.
                let pass = PassInfo { left: card(&req["right"])?, partner: card(&req["partner"])?, right: card(&req["left"])? };
                self.passes.push((s, pass));
                if self.passes.len() == 4 {
                    for (s, pass) in std::mem::take(&mut self.passes) {
                        self.apply(Action::PassCards { seat: s, pass })?;
                    }
                }
                Ok(json!({}))
            }
            "play" => {
                let s = seat(req)?;
                self.expect_turn(s)?;
                let wanted = sorted_indices(&cards(&req["cards"])?);
                let combo = app_readings(self.state.legal_plays(s))
                    .into_iter()
                    .find(|c| sorted_indices(&c.cards) == wanted)
                    .ok_or_else(|| format!("seat {s} played {wanted:?}, not legal in this engine"))?;
                self.apply(Action::Play { seat: s, cards: combo.cards, phoenix_as: combo.phoenix_as })?;
                if self.state.pending() == Pending::Wish(s) {
                    let rank = req["wish"].as_u64().map(|r| r as u8);
                    self.apply(Action::Wish { seat: s, rank })?;
                }
                Ok(json!({}))
            }
            "pass" => {
                let s = seat(req)?;
                self.expect_turn(s)?;
                self.apply(Action::PassTurn { seat: s })?;
                Ok(json!({}))
            }
            "dragon" => {
                let s = seat(req)?;
                self.settle()?;
                let to = req["to"].as_u64().ok_or("dragon needs to")? as Seat;
                self.apply(Action::GiveDragon { seat: s, to })?;
                Ok(json!({}))
            }
            "decide" => self.decide(req),
            other => Err(format!("unknown op {other:?}")),
        }
    }

    fn round(&mut self, req: &Value) -> Answer {
        let game = req["game"].as_str().ok_or("round needs game")?.to_string();
        if game != self.game {
            self.state = GameState::new(Settings::default());
            self.new_bots(seed_of(&game))?;
            self.game = game;
        }
        let hands = req["hands"].as_array().ok_or("round needs hands")?;
        // Seat i gets deck[14i..14i + 14], the first eight before the Grand Tichu.
        let mut deck = vec![];
        for hand in hands {
            let hand = cards(hand)?;
            if hand.len() != 14 {
                return Err(format!("a hand of {} cards", hand.len()));
            }
            deck.extend(hand);
        }
        if hands.len() != 4 || deck.len() != 56 {
            return Err("round needs four hands".into());
        }
        if let Some(scores) = req["scores"].as_array() {
            for (team, s) in scores.iter().enumerate().take(2) {
                self.state.scores[team] = s.as_i64().unwrap_or(0) as i32;
            }
        }
        self.passes.clear();
        self.state.start_round(deck);
        Ok(json!({}))
    }

    fn decide(&mut self, req: &Value) -> Answer {
        let s = seat(req)?;
        match req["kind"].as_str().unwrap_or("") {
            "grand" => {
                let view = self.state.view(s);
                Ok(json!({ "call": self.bots[s].grand_tichu(&view) }))
            }
            "tichu" => {
                self.settle()?;
                let call = self.state.can_call_small_tichu(s) && {
                    let view = self.state.view(s);
                    self.bots[s].small_tichu(&view)
                };
                Ok(json!({ "call": call }))
            }
            "schupf" => {
                if self.state.phase != Phase::Passing {
                    return Err(format!("schupf asked in {:?}", self.state.phase));
                }
                let view = self.state.view(s);
                let pass = self.bots[s].pass_cards(&view);
                Ok(json!({ "left": pass.right.index(), "partner": pass.partner.index(), "right": pass.left.index() }))
            }
            "play" => {
                self.expect_turn(s)?;
                let mut plays = app_readings(self.state.legal_plays(s));
                // The app's wish rule: while the wish can be met, every play,
                // a bomb too, holds the wished rank (this engine lets any
                // bomb through).
                if let Some(w) = self.state.wish {
                    if plays.iter().any(|c| c.contains_rank(w)) {
                        plays.retain(|c| c.contains_rank(w));
                    }
                }
                let can_pass = self.state.can_pass(s);
                let view = self.state.view(s);
                match self.bots[s].play(&view, &plays, can_pass) {
                    None if can_pass => Ok(json!({ "pass": true })),
                    None => Err("the bot passed where it must play".into()),
                    Some(i) => {
                        let combo = plays.get(i).ok_or(format!("play index {i} of {}", plays.len()))?;
                        let mut wish = None;
                        if combo.cards.contains(&MAH_JONG) {
                            // The wish comes after the play: ask on a copy.
                            let mut after = self.state.clone();
                            after
                                .apply(&Action::Play { seat: s, cards: combo.cards.clone(), phoenix_as: combo.phoenix_as })
                                .map_err(|e| format!("{e:?}"))?;
                            if after.pending() == Pending::Wish(s) {
                                wish = self.bots[s].wish(&after.view(s));
                            }
                        }
                        Ok(json!({ "cards": sorted_indices(&combo.cards), "wish": wish }))
                    }
                }
            }
            "dragon" => {
                self.settle()?;
                let view = self.state.view(s);
                Ok(json!({ "to": self.bots[s].dragon_recipient(&view) }))
            }
            other => Err(format!("unknown decision {other:?}")),
        }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let bot_name = match args.iter().position(|a| a == "--bot") {
        Some(i) => args.get(i + 1).cloned().unwrap_or_default(),
        None => "best".to_string(),
    };
    let mut bridge = match Bridge::new(bot_name) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("tichu_bridge: {e}");
            std::process::exit(2);
        }
    };
    let stdin = io::stdin();
    let mut out = io::stdout().lock();
    for line in stdin.lock().lines() {
        let line = line.expect("stdin");
        if line.trim().is_empty() {
            continue;
        }
        let answer = match serde_json::from_str::<Value>(&line) {
            Ok(req) => bridge.handle(&req),
            Err(e) => Err(format!("bad request: {e}")),
        };
        let text = match answer {
            Ok(v) => v.to_string(),
            Err(e) => json!({ "error": e }).to_string(),
        };
        writeln!(out, "{text}").expect("stdout");
        out.flush().expect("stdout");
    }
}
