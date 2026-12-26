const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];
const theme = $("#theme");
const updateLabel = () =>
  theme.setAttribute(
    "aria-label",
    document.documentElement.dataset.theme === "dark" ? "Use light mode" : "Use dark mode",
  );
updateLabel();
theme.onclick = () => {
  const next = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
  document.documentElement.dataset.theme = next;
  updateLabel();
  try {
    localStorage.setItem("petal-theme", next);
  } catch {}
};

// The sample notes: picked up and put down anywhere in the garden, as in Petal.
const garden = $(".garden");
const resetPapers = [];
let above = 1;
for (const paper of $$(".paper")) {
  let x = 0,
    y = 0,
    grab;
  resetPapers.push(() => {
    x = y = 0;
    grab = null;
    paper.classList.remove("held");
    paper.style.translate = "";
    paper.style.zIndex = "";
  });
  paper.onpointerdown = (event) => {
    if (event.button || !event.isPrimary) return;
    const box = paper.getBoundingClientRect(),
      room = garden.getBoundingClientRect();
    grab = {
      x: event.clientX - x,
      y: event.clientY - y,
      left: room.left - box.left + x,
      right: room.right - box.right + x,
      up: room.top - box.top + y,
      down: room.bottom - box.bottom + y,
    };
    paper.setPointerCapture(event.pointerId);
    paper.style.zIndex = ++above;
    paper.classList.add("held");
  };
  paper.onpointermove = (event) => {
    if (!grab || !paper.hasPointerCapture(event.pointerId)) return;
    x = Math.min(grab.right, Math.max(grab.left, event.clientX - grab.x));
    y = Math.min(grab.down, Math.max(grab.up, event.clientY - grab.y));
    paper.style.translate = `${x}px ${y}px`;
    garden.classList.add("moved");
  };
  paper.onlostpointercapture = () => {
    grab = null;
    paper.classList.remove("held");
  };
}

// Drag offsets belong to one layout. On rotation or resize a note could otherwise end up outside the garden.
new ResizeObserver(() => {
  if (above === 1) return;
  for (const reset of resetPapers) reset();
  above = 1;
  garden.classList.remove("moved");
}).observe(garden);

// The example a section shows is kept in the address (?note=pdf), so a link or a refresh opens on it.
function examplesIn(section, name) {
  const buttons = $$("[data-show]", $(section)),
    images = $$(".screen img", $(section));
  const show = (index) =>
    buttons.forEach((button, i) => {
      images[i].hidden = i !== index;
      button.setAttribute("aria-pressed", String(i === index));
    });
  const asked = new URLSearchParams(location.search).get(name);
  show(
    Math.max(
      0,
      buttons.findIndex((button) => button.dataset.show === asked),
    ),
  );
  buttons.forEach((button, index) => {
    button.onclick = () => {
      show(index);
      const address = new URL(location);
      if (index) address.searchParams.set(name, button.dataset.show);
      else address.searchParams.delete(name);
      history.replaceState(null, "", address);
    };
  });
}
examplesIn("#notes", "note");
examplesIn("#ai", "ask");
