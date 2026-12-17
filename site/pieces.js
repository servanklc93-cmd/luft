// Chess pieces drawn for this page, on a 48 x 48 canvas.
const base = '<path d="M12 42h24v-4l-3-3H15l-3 3z"/>';
const shapes = {
  p: `<path d="M17 35c1-6 4-8 4-13h6c0 5 3 7 4 13z"/><circle cx="24" cy="16" r="6.5"/>${base}`,
  n: `<path d="M15 35c0-8 8-10 8-16-3 1-5 4-9 4-2 0-4-2-3-4l6-9 2-5 4 3c8 1 12 9 11 27z"/><path class="detail" d="M19.5 14.5v.1M28 12c3 4 4 10 3.5 18"/>${base}`,
  b: `<path d="M16 35c2-4 2-5 1-8-4-7 2-13 7-18 5 5 11 11 7 18-1 3-1 4 1 8z"/><circle cx="24" cy="7.5" r="2.6"/><path class="detail" d="M24 15v9M20 19.5h8"/>${base}`,
  r: `<path d="M16 35l2-17h12l2 17z"/><path d="M13 8h5v4h4V8h4v4h4V8h5v7l-4 4H17l-4-4z"/>${base}`,
  q: `<path d="M15 35L9 14l8 8 2-12 5 11 5-11 2 12 8-8-6 21z"/><circle cx="9" cy="12" r="2.3"/><circle cx="19" cy="8" r="2.3"/><circle cx="29" cy="8" r="2.3"/><circle cx="39" cy="12" r="2.3"/><path class="detail" d="M16 30h16"/>${base}`,
  k: `<path d="M15 35c-9-8-5-17 1-17 4 0 7 3 8 6 1-3 4-6 8-6 6 0 10 9 1 17z"/><path d="M24 23c-4-5-3-8 0-10 3 2 4 5 0 10z"/><path fill="none" d="M24 13V4M20 7.5h8"/><path class="detail" d="M16 31h16"/>${base}`,
};

const parser = new DOMParser();

/** An SVG element for a FEN letter. */
export function piece(letter) {
  const color = letter === letter.toUpperCase() ? 'white' : 'black';
  const source = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48" class="piece ${color}">${shapes[letter.toLowerCase()]}</svg>`;
  return document.importNode(parser.parseFromString(source, 'image/svg+xml').documentElement, true);
}
