// Keyboard shortcuts as keycaps: one cap per key. Modifier symbols sit side
// by side (⇧ ⌘ 4); a modifier spelled as a word joins with a plus (Ctrl + B).
// kbd("⇧⌘4") returns HTML; anything that is not a shortcut comes back as
// plain text, so it is safe to pass any label through it.
const KEY_NAMES = { "⌘": "Command", "⇧": "Shift", "⌥": "Option", "⌃": "Control", "␣": "Space", "←": "Left", "→": "Right", "↑": "Up", "↓": "Down" };
const KEY_WORDS = { ctrl: "Ctrl", control: "Ctrl", space: "Space", esc: "Esc", return: "Return", tab: "Tab" };

function kbdToken(token) {
  const word = KEY_WORDS[token.toLowerCase()];
  if (word) return [word];
  const caps = [];
  let rest = token;
  while (rest && "⌘⇧⌥⌃".includes(rest[0])) { caps.push(rest[0]); rest = rest.slice(1); }
  if (rest) caps.push(rest === "␣" ? "Space" : rest.toUpperCase());
  return caps;
}
function isShortcut(text) {
  const t = String(text).trim();
  return /^[⌘⇧⌥⌃]+.{1,6}$/u.test(t) || /^[⌫⌦⎋↩]$/u.test(t) || /^(ctrl|control)(\s*\+\s*\S+)?$/i.test(t) || /^(space|esc|return|tab|[A-Z0-9]|[←→↑↓](\s[←→↑↓])?)$/i.test(t);
}
function kbd(text) {
  const t = String(text ?? "").trim();
  if (!t || !isShortcut(t)) return t;
  const cap = (c) => `<kbd>${c}</kbd>`;
  // "Ctrl + B" or "ctrl": a word modifier, joined with a plus.
  const word = t.match(/^(ctrl|control)\s*\+\s*(\S+)$/i);
  const groups = word ? [[cap("Ctrl"), '<span class="plus">+</span>', ...kbdToken(word[2]).map(cap)]] : t.split(/\s+/).map(tok => kbdToken(tok).map(cap));
  const label = t.replace(/[⌘⇧⌥⌃␣←→↑↓]/g, (c) => `${KEY_NAMES[c]} `).trim();
  return `<span class="kbd" aria-label="${label}">${groups.map(g => g.join("")).join('<span class="gap"></span>')}</span>`;
}
/** Turns the text of every matching element into keycaps. */
function kbdify(root = document, selector = "[data-kbd]") {
  root.querySelectorAll(selector).forEach((el) => { if (!el.querySelector(".kbd") && isShortcut(el.textContent)) el.innerHTML = kbd(el.textContent); });
}
