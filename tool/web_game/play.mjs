// Plays one full game against the bots in the web build, as a player would:
// it serves the bundle, opens it in Chrome, starts "Play vs AI" and plays
// until the match is complete. Fails (exit code 1) when the game does not
// get there: nothing changes on the page for a while, the page reports an
// error, or the time is up.
//
//   tool/build_web.sh build
//   cd tool/web_game && npm ci && node play.mjs
//
// Options: --dir=<bundle> (default build/web), --seed=<n>, --out=<directory
// of a failure's screenshot> (default build/web_game). $CHROME is the browser
// to run, default the installed Google Chrome.
//
// The bundle is the one that is deployed, without test hooks. So that every
// run plays the same game, Math.random, which seeds the deals, is replaced by
// a seeded generator. Only the bundle's own server is reachable: the game
// needs no network, and a test must not write game records.
import { createServer } from 'node:http';
import { mkdir, readFile } from 'node:fs/promises';
import { extname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { chromium, errors } from 'playwright-core';

const root = fileURLToPath(new URL('../..', import.meta.url));
const { values: args } = parseArgs({
  options: {
    dir: { type: 'string', default: join(root, 'build/web') },
    out: { type: 'string', default: join(root, 'build/web_game') },
    seed: { type: 'string', default: '3' },
  },
});

/** The whole game must be over by then. */
const gameTimeout = 5 * 60_000;
/** The longest wait for the page to change: a bot's move, a celebration. */
const stallTimeout = 30_000;
/**
 * How long the app may take to show what can be played: the suggested cards,
 * or that the tapped ones can. Too short, and a slow machine plays another
 * game.
 */
const selectionTimeout = 1000;
/** A button may be gone, or disabled, by the time it is clicked. */
const clickTimeout = 5000;
/** How long a pressed button may take to show an effect. */
const pressTimeout = 3000;
const pollInterval = 25;

const mimeTypes = {
  '.html': 'text/html',
  '.js': 'text/javascript',
  '.mjs': 'text/javascript',
  '.json': 'application/json',
  '.wasm': 'application/wasm',
  '.png': 'image/png',
};

/** Serves [dir] below the base href of its index.html. */
async function serve(dir) {
  const index = await readFile(join(dir, 'index.html'), 'utf8');
  const base = index.match(/<base href="([^"]+)"/)[1];
  const server = createServer(async (request, response) => {
    const path = decodeURIComponent(new URL(request.url, 'http://x').pathname);
    const file = normalize(path.slice(base.length) || 'index.html');
    try {
      if (!path.startsWith(base) || file.startsWith('..')) throw new Error(path);
      const body = await readFile(join(dir, file));
      response.setHeader(
        'content-type',
        mimeTypes[extname(file)] ?? 'application/octet-stream',
      );
      response.end(body);
    } catch {
      response.writeHead(404).end();
    }
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  return { server, url: `http://127.0.0.1:${server.address().port}${base}` };
}

/** Runs in the page before the app: a seeded Math.random (mulberry32). */
function seedRandom(seed) {
  let state = seed;
  Math.random = () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 2 ** 32;
  };
}

/**
 * What the app shows, from its accessibility tree: its text, the labelled
 * buttons (true: enabled) and the number of cards that can be tapped, which
 * have no label.
 */
function readScreen() {
  const texts = [];
  const buttons = {};
  let cards = 0;
  for (const node of document.querySelectorAll(
    'flt-semantics, flt-semantics-img',
  )) {
    const isButton = node.getAttribute('role') === 'button';
    const label =
      node.getAttribute('aria-label') ??
      [...node.childNodes]
        .filter((child) => isButton || !child.nodeName.startsWith('FLT-'))
        .map((child) => child.textContent)
        .join('');
    if (!isButton) {
      if (label) texts.push(label);
    } else if (label) {
      buttons[label] = node.getAttribute('aria-disabled') !== 'true';
    } else {
      cards++;
    }
  }
  // Without the tooltips of the buttons below the pointer.
  const text = texts.join('\n').replace(/^(Pass \(P\)|Play \(Enter\))$/gm, '').trim();
  return { text, buttons, cards };
}

/** A game that cannot go on: reported with what the page showed. */
class GameFailure extends Error {}

class Player {
  constructor(page) {
    this.page = page;
    this.moves = 0;
    this.rounds = 0;
    this.pageError = null;
    /** What the app logged, for the report of a failure. */
    this.log = [];
    this.shown = '';
    this.shownSince = Date.now();
    page.on('pageerror', (error) => (this.pageError ??= error));
    page.on('console', (message) => {
      // Without its complaints that there is no network.
      if (message.type() === 'log' && !message.text().includes('Failed to fetch')) {
        this.log.push(message.text());
      }
    });
  }

  /** What the page shows now; fails once it has been stuck for too long. */
  async read() {
    if (this.pageError) {
      // A Dart error has no message here: the app logs it.
      const message = `The app failed: ${this.pageError.message}`;
      throw new GameFailure(message.trim());
    }
    const screen = await this.page.evaluate(readScreen);
    const shown = JSON.stringify(screen);
    if (shown !== this.shown) {
      this.shown = shown;
      this.shownSince = Date.now();
    } else if (Date.now() - this.shownSince > stallTimeout) {
      throw new GameFailure(
        `Nothing happened for ${stallTimeout / 1000} s (move ${this.moves}).`,
      );
    }
    return screen;
  }

  /**
   * Waits until [condition] holds for the screen; false if it does not
   * within [timeout] (default: as long as the page is not stuck).
   */
  async waitFor(condition, timeout = Infinity) {
    const end = Date.now() + timeout;
    while (!condition(await this.read())) {
      if (Date.now() > end) return false;
      await this.page.waitForTimeout(pollInterval);
    }
    return true;
  }

  /** Waits until the page shows something else than [screen]. */
  waitForChange(screen, timeout) {
    const before = JSON.stringify(screen);
    return this.waitFor((now) => JSON.stringify(now) !== before, timeout);
  }

  press(name) {
    return this.click(this.page.getByRole('button', { name, exact: true }));
  }

  /** Taps the card at [index] of those shown: from the left, highest first. */
  tapCard(index) {
    return this.click(
      this.page.locator('flt-semantics[role=button]:empty').nth(index),
      // The next card covers all but the left edge.
      { x: 8, y: 40 },
    );
  }

  /** Clicks [button]; false when it was gone or disabled meanwhile. */
  async click(button, position) {
    try {
      await button.click({ position, timeout: clickTimeout });
      return true;
    } catch (error) {
      if (error instanceof errors.TimeoutError) return false;
      throw error;
    }
  }

  /** Plays from the home screen to the end of the match. */
  async playMatch() {
    await this.waitFor((now) => now.buttons['Play vs AI']);
    await this.press('Play vs AI');
    const end = Date.now() + gameTimeout;
    for (;;) {
      const screen = await this.read();
      if ('Finish' in screen.buttons) return screen;
      if (Date.now() > end) {
        throw new GameFailure(
          `The game was not over after ${gameTimeout / 60_000} minutes.`,
        );
      }
      await this.act(screen);
    }
  }

  /** Does what [screen] asks the player for, or waits for the others. */
  async act(screen) {
    const { text, buttons } = screen;
    const canPress = (name) => buttons[name] === true;
    const pressAndWait = async (name) => {
      // No such button yet, or no longer, while a dialog opens or closes.
      if (name !== undefined && !(await this.press(name))) return;
      if (name === 'PLAY' || name === 'Pass') this.logMove(name, screen);
      // Pressed again after a while: a dialog that is still opening may miss
      // the first click.
      await this.waitForChange(screen, pressTimeout);
    };

    if (text.includes('Who receives the dragon?')) {
      const opponent = Object.keys(buttons).find((name) => botNames.has(name));
      return pressAndWait(opponent);
    }
    if (text.includes('Phoenix in the full house')) {
      const reading = Object.keys(buttons).find((name) => name !== 'Cancel');
      return pressAndWait(reading);
    }
    if (canPress('Confirm')) return pressAndWait('Confirm'); // The wish.
    if (canPress('Continue to score')) return pressAndWait('Continue to score');
    if (canPress('Next')) return pressAndWait('Next'); // The winners.
    if (canPress('Start next round')) {
      this.rounds++;
      console.log(`Round ${this.rounds}: ${score(screen)}`);
      return pressAndWait('Start next round');
    }
    if (text.includes('Grand Tichu?')) {
      return canPress('No') ? pressAndWait('No') : this.waitForChange(screen);
    }
    if ('Schupf' in buttons) {
      if (canPress('Schupf')) return pressAndWait('Schupf');
      return this.pickSchupf();
    }
    if (!('PLAY' in buttons)) return this.waitForChange(screen);

    // The suggested play, the last cards, or the cards passed to us.
    if (canPress('PLAY')) return pressAndWait('PLAY');
    if (canPress('Pass')) {
      if (await this.waitForChange(screen, selectionTimeout)) return;
      return pressAndWait('Pass');
    }
    if (text.includes('Your turn') && !text.includes('Played by')) {
      return this.lead(screen);
    }
    return this.waitForChange(screen);
  }

  /** Logs the move with the table it is made on, to compare two games. */
  logMove(move, { text }) {
    this.moves++;
    const table = text.replace(/^[^]*TO \d+/, '').replace(/\s+/g, ' ');
    console.log(`  ${this.moves}. ${move}:${table}`);
  }

  /** Picks the three lowest cards to pass. */
  async pickSchupf() {
    for (let picked = 0; picked < 3; picked++) {
      await this.tapCard(-1);
      await this.page.waitForTimeout(100);
    }
    await this.waitFor((now) => now.buttons.Schupf);
  }

  /** Leads the lowest card that may be led (a wish may rule some out). */
  async lead(screen) {
    for (let card = screen.cards - 1; card >= 0; card--) {
      if (!(await this.tapCard(card))) return;
      if (await this.waitFor((now) => now.buttons.PLAY, selectionTimeout)) return;
      if (!(await this.tapCard(card))) return;
    }
  }
}

const botNames = new Set(['Alice', 'Bob', 'Carol']);

/** The totals on the round summary: our team's, the other team's. */
function score({ text }) {
  return text.match(/Total\s+(-?\d+)\s+(-?\d+)/).slice(1).join(' : ');
}

const { server, url } = await serve(args.dir);
const browser = await chromium.launch(
  process.env.CHROME
    ? { executablePath: process.env.CHROME }
    : { channel: 'chrome' },
);
const page = await browser.newPage({ viewport: { width: 1280, height: 800 } });
const player = new Player(page);
try {
  await page.route(
    (target) => target.origin !== new URL(url).origin,
    (route) => route.abort(),
  );
  await page.addInitScript(seedRandom, Number(args.seed));
  // The bots move without a pause for the player to follow them.
  await page.addInitScript(() => {
    localStorage.setItem(
      'flutter.profile.gameOptions',
      JSON.stringify(JSON.stringify({ opponentDelaySeconds: 0, soundEnabled: false })),
    );
  });
  const start = Date.now();
  await page.goto(url);
  // Flutter builds the accessibility tree once asked for.
  await page.locator('flt-semantics-placeholder').dispatchEvent('click');
  // The bots' nets, so that every run plays with the same bots.
  await page.waitForLoadState('networkidle');
  const end = await player.playMatch();
  console.log(`Match complete: ${score(end)}`);
  console.log(`${player.moves} moves, ${Math.round((Date.now() - start) / 1000)} s`);
  await player.press('Finish');
  await player.waitFor((now) => now.buttons['Play vs AI']);
} catch (error) {
  process.exitCode = 1;
  console.error(error instanceof GameFailure ? error.message : error);
  await mkdir(args.out, { recursive: true });
  await page.screenshot({ path: join(args.out, 'failure.png') });
  const screen = await page.evaluate(readScreen);
  console.error(`The app logged:\n${player.log.slice(-10).join('\n')}`);
  console.error(`The page showed: ${JSON.stringify(screen, null, 2)}`);
} finally {
  await browser.close();
  server.close();
}
