import { piece } from './pieces.js';

const $ = (id) => document.getElementById(id);
const START = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';
const NAMES = { p: 'pawn', n: 'knight', b: 'bishop', r: 'rook', q: 'queen', k: 'king' };
const square = (i) => String.fromCharCode(97 + (i % 8)) + (1 + (i >> 3));

// MARK: the engine, in a worker so that the page stays alive while it thinks

const worker = new Worker('worker.js', { type: 'module' });
const waiting = new Map();
let nextId = 1;
let ready = false;

function ask(text, onInfo) {
  return new Promise((resolve) => {
    const id = nextId++;
    waiting.set(id, { resolve, onInfo });
    worker.postMessage({ id, text });
  });
}

worker.onmessage = ({ data }) => {
  if (data.type === 'ready') {
    ready = true;
  } else if (data.type === 'failed') {
    $('status').textContent = `The engine could not start: ${data.message}`;
  } else if (data.type === 'info') {
    waiting.get(data.id)?.onInfo?.(data.line);
  } else if (data.type === 'answer') {
    waiting.get(data.id)?.resolve(data.lines);
    waiting.delete(data.id);
  }
};

// MARK: the game

const game = { moves: [], sans: [], boards: [START], legal: [], state: 'playing', human: 'w', chosen: null, thinking: false, busy: true, round: 0 };
// `round` goes up whenever the game changes from outside. Whoever waited for the engine
// compares it afterwards, and stops if the game it was working on is gone.

const history = () => `${START};${game.moves.join(' ')}`;

/** Letters by square, a1 first. */
function letters(fen) {
  const out = Array(64).fill(null);
  fen.split(' ')[0].split('/').forEach((rank, r) => {
    let f = 0;
    for (const c of rank) {
      if (c >= '1' && c <= '8') f += Number(c);
      else out[(7 - r) * 8 + f++] = c;
    }
  });
  return out;
}

const fenNow = () => game.boards.at(-1);
const turn = () => fenNow().split(' ')[1];

/** Standard notation, from the board before the move and the moves that were legal there. */
function notation(move, fen, legal, after) {
  const at = letters(fen);
  const index = (s) => s.charCodeAt(0) - 97 + 8 * (Number(s[1]) - 1);
  const [from, to] = [move.slice(0, 2), move.slice(2, 4)];
  const p = at[index(from)].toLowerCase();
  const end = after === 'mate' ? '#' : after === 'check' ? '+' : '';
  if (p === 'k' && Math.abs(index(from) - index(to)) === 2) return (to[0] === 'g' ? 'O-O' : 'O-O-O') + end;
  const takes = at[index(to)] || (p === 'p' && from[0] !== to[0]) ? 'x' : '';
  if (p === 'p') return (takes ? from[0] : '') + takes + to + (move[4] ? `=${move[4].toUpperCase()}` : '') + end;
  const rivals = legal.filter((m) => m.slice(2, 4) === to && m.slice(0, 2) !== from && at[index(m)]?.toLowerCase() === p);
  let which = '';
  if (rivals.length) {
    if (!rivals.some((m) => m[0] === from[0])) which = from[0];
    else if (!rivals.some((m) => m[1] === from[1])) which = from[1];
    else which = from;
  }
  return p.toUpperCase() + which + takes + to + end;
}

/** Asks for the legal moves; false if the game changed meanwhile. */
async function refresh() {
  const { round } = game;
  const lines = await ask(`state ${history()}`);
  if (round !== game.round) return false;
  game.state = lines[0].slice(6);
  game.legal = lines[2].slice(6).split(' ').filter(Boolean);
  game.fen = lines[1].slice(4);
  return true;
}

async function play(move) {
  const before = fenNow();
  const { legal } = game;
  game.moves.push(move);
  game.chosen = null;
  game.busy = true;
  if (!(await refresh())) return false;
  game.busy = false;
  game.sans.push(notation(move, before, legal, game.state));
  game.boards.push(game.fen);
  draw();
  return true;
}

const over = () => !['playing', 'check'].includes(game.state);

async function engineMove() {
  if (over() || turn() === game.human) return;
  const { round } = game;
  game.thinking = true;
  draw();
  const white = turn() === 'w';
  const [time, nodes] = $('strength').value.split(',');
  const lines = await ask(`go ${time === '0' ? 10000 : time} ${nodes} ${history()}`, (l) => round === game.round && showInfo(l, white));
  if (round !== game.round) return; // a new game started meanwhile
  game.thinking = false;
  await play(lines.at(-1).split(' ')[1]);
}

async function start(human) {
  Object.assign(game, { moves: [], sans: [], boards: [START], human, chosen: null, thinking: false, busy: true, round: game.round + 1 });
  for (const id of ['score', 'depth', 'nodes', 'speed']) $(id).textContent = '–';
  $('line').textContent = '';
  $('bar').firstElementChild.style.height = '50%';
  draw();
  ask('new');
  if (!(await refresh())) return;
  game.busy = false;
  draw();
  engineMove();
}

async function choose(i) {
  if (game.busy || game.thinking || over() || turn() !== game.human) return;
  const s = square(i);
  const moves = game.legal.filter((m) => m.slice(0, 2) === game.chosen && m.slice(2, 4) === s);
  if (moves.length) {
    // always a queen, unless the player asks for something else
    let move = moves[0];
    if (moves.length > 1) {
      const answer = (prompt('Promote to q, r, b or n?', 'q') ?? 'q').trim().toLowerCase()[0];
      move = moves.find((m) => m[4] === answer) ?? moves.find((m) => m[4] === 'q');
    }
    if (await play(move)) engineMove();
    return;
  }
  game.chosen = game.legal.some((m) => m.startsWith(s)) && game.chosen !== s ? s : null;
  draw();
}

// MARK: drawing

const cells = [];
for (let i = 0; i < 64; i++) {
  const b = document.createElement('button');
  b.type = 'button';
  b.addEventListener('click', () => choose(Number(b.dataset.square)));
  cells.push(b);
  $('board').append(b);
}
$('board').addEventListener('keydown', (e) => {
  const step = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -8, ArrowDown: 8 }[e.key];
  const to = cells.indexOf(document.activeElement) + step;
  if (step && to >= 0 && to < 64) { cells[to].focus(); e.preventDefault(); }
});

function draw() {
  const at = letters(fenNow());
  const flipped = game.human === 'b';
  const last = game.moves.at(-1);
  const targets = game.legal.filter((m) => m.slice(0, 2) === game.chosen).map((m) => m.slice(2, 4));
  const inCheck = ['check', 'mate'].includes(game.state) ? (turn() === 'w' ? 'K' : 'k') : null;
  cells.forEach((cell, n) => {
    const file = flipped ? 7 - (n % 8) : n % 8;
    const rank = flipped ? n >> 3 : 7 - (n >> 3);
    const i = rank * 8 + file;
    const s = square(i);
    const letter = at[i];
    cell.dataset.square = i;
    cell.tabIndex = n === 0 ? 0 : -1;
    cell.className = [(file + rank) % 2 === 0 && 'dark', last && (last.slice(0, 2) === s || last.slice(2, 4) === s) && 'last',
      game.chosen === s && 'chosen', targets.includes(s) && 'target', targets.includes(s) && letter && 'taken',
      letter && letter === inCheck && 'check'].filter(Boolean).join(' ');
    cell.setAttribute('aria-label', `${s}${letter ? `, ${letter === letter.toUpperCase() ? 'white' : 'black'} ${NAMES[letter.toLowerCase()]}` : ''}${targets.includes(s) ? ', can move here' : ''}`);
    cell.replaceChildren();
    if (n % 8 === 0) cell.append(label('rank', rank + 1));
    if (n >= 56) cell.append(label('file', 'abcdefgh'[file]));
    if (letter) cell.append(piece(letter));
  });
  $('bar').classList.toggle('flipped', flipped);
  $('undo').disabled = game.busy || game.moves.length < (game.human === 'w' ? 1 : 2) || game.thinking;

  const yours = turn() === game.human;
  $('status').textContent = {
    mate: yours ? 'Checkmate. The engine wins.' : 'Checkmate. You win!',
    stalemate: 'Stalemate: a draw.',
    material: 'A draw: neither side can mate any more.',
    fifty: 'A draw: fifty moves without a capture or a pawn move.',
    repetition: 'A draw: the same position three times.',
  }[game.state] ?? (game.busy && !ready ? 'Loading the engine…' : game.thinking ? 'Thinking…' : yours ? (game.state === 'check' ? 'You are in check.' : 'Your move.') : '');

  $('moves').replaceChildren(...game.sans.flatMap((s, i) => {
    if (i % 2) return [];
    const li = document.createElement('li');
    li.dataset.n = i / 2 + 1;
    li.textContent = [s, game.sans[i + 1]].filter(Boolean).join(' ');
    return [li];
  }));
  $('moves').scrollTop = 1e6;
}

function label(kind, text) {
  const e = document.createElement('small');
  e.className = kind;
  e.textContent = text;
  return e;
}

/** "info depth nodes ms cp|mate value moves…", with the score for the side that thinks. */
function showInfo(line, white) {
  const [, depth, nodes, ms, kind, value, ...moves] = line.split(' ');
  const score = Number(value) * (white ? 1 : -1);
  $('score').textContent = kind === 'mate' ? `mate in ${Math.abs(score)}` : `${score > 0 ? '+' : score < 0 ? '−' : ''}${(Math.abs(score) / 100).toFixed(2)}`;
  $('depth').textContent = depth;
  $('nodes').textContent = Number(nodes).toLocaleString('en');
  $('speed').textContent = Number(ms) > 20 ? `${Math.round(nodes / ms).toLocaleString('en')}k` : '–';
  $('line').textContent = `Expects ${moves.slice(0, 8).join(' ')}`;
  const share = kind === 'mate' ? (score > 0 ? 1 : 0) : 1 / (1 + 10 ** (-score / 400));
  $('bar').firstElementChild.style.height = `${share * 100}%`;
  $('bar').setAttribute('aria-label', `White's expected score: ${Math.round(share * 100)}%`);
}

$('new-white').addEventListener('click', () => start('w'));
$('new-black').addEventListener('click', () => start('b'));
$('undo').addEventListener('click', async () => {
  if (game.thinking || game.busy) return;
  // back to the player's last turn
  const n = turn() === game.human ? 2 : 1;
  for (const list of [game.moves, game.sans]) list.splice(-n);
  game.boards.splice(-n);
  game.chosen = null;
  game.busy = true;
  game.round++;
  if (!(await refresh())) return;
  game.busy = false;
  draw();
});

// MARK: what it learned

const SVG = 'http://www.w3.org/2000/svg';
function svg(name, attributes, text) {
  const e = document.createElementNS(SVG, name);
  for (const [k, v] of Object.entries(attributes)) e.setAttribute(k, v);
  if (text !== undefined) e.textContent = text;
  return e;
}

function drawValues(learned) {
  const [w, h, left, right, top, bottom] = [560, 340, 40, 74, 12, 30];
  const series = learned.generations;
  const max = Math.max(...series.flat());
  const x = (g) => left + ((w - left - right) * g) / (series.length - 1);
  const y = (v) => h - bottom - ((h - top - bottom) * v) / max;
  const root = svg('svg', { viewBox: `0 0 ${w} ${h}`, role: 'img', 'aria-label': `Piece values by generation. In the last: ${Object.values(NAMES).slice(0, 5).map((n, i) => `${n} ${series.at(-1)[i]}`).join(', ')}.` });
  const step = max > 1000 ? 250 : 100;
  for (let v = 0; v <= max; v += step) {
    root.append(svg('line', { x1: left, x2: w - right, y1: y(v), y2: y(v), class: 'grid' }), svg('text', { x: left - 6, y: y(v) + 4, 'text-anchor': 'end' }, v));
  }
  series.forEach((_, g) => root.append(svg('text', { x: x(g), y: h - 10, 'text-anchor': 'middle' }, g)));
  // names at the right end, pushed apart where values are close
  let lowest = Infinity;
  const places = [0, 1, 2, 3, 4].map((p) => ({ p, y: y(series.at(-1)[p]) + 4 })).sort((a, b) => b.y - a.y);
  for (const place of places) { place.y = Math.min(place.y, lowest - 14); lowest = place.y; }
  for (const { p, y: labelY } of places) {
    root.append(svg('path', { class: 'curve', d: series.map((v, g) => `${g ? 'L' : 'M'}${x(g)} ${y(v[p])}`).join('') }));
    series.forEach((v, g) => root.append(svg('circle', { cx: x(g), cy: y(v[p]), r: 2.6 })));
    root.append(svg('text', { x: w - right + 8, y: labelY, class: 'name' }, Object.values(NAMES)[p]));
  }
  $('values').replaceChildren(root);
}

function drawHeat(learned, p) {
  const table = learned.squares[p][Number($('stage').value)];
  // pawns never stand on the first or last rank
  const used = table.map((v, i) => (p === 0 && (i < 8 || i >= 56) ? null : v));
  const known = used.filter((v) => v !== null);
  const mean = known.reduce((a, b) => a + b, 0) / known.length;
  const spread = Math.max(...known.map((v) => Math.abs(v - mean)), 1);
  $('heat').replaceChildren(...Array.from({ length: 64 }, (_, n) => {
    const v = used[(7 - (n >> 3)) * 8 + (n % 8)];
    const cell = document.createElement('div');
    if (v === null) return cell;
    const d = Math.round(v - mean);
    const strength = Math.sqrt(Math.abs(v - mean) / spread);
    cell.style.backgroundColor = `color-mix(in oklab, ${d >= 0 ? '#1f9c86' : '#c65a3a'} ${Math.round(strength * 85)}%, var(--panel))`;
    cell.textContent = d > 0 ? `+${d}` : String(d).replace('-', '−');
    return cell;
  }));
}

fetch('learned.json').then((r) => r.json()).then((learned) => {
  drawValues(learned);
  let current = 1;
  const buttons = Object.values(NAMES).map((name, p) => {
    const b = document.createElement('button');
    b.type = 'button';
    b.textContent = name;
    b.addEventListener('click', () => { current = p; update(); });
    return b;
  });
  const update = () => {
    buttons.forEach((b, p) => b.setAttribute('aria-pressed', String(p === current)));
    drawHeat(learned, current);
  };
  $('pieces').append(...buttons);
  $('stage').addEventListener('change', update);
  update();
});

start('w');
