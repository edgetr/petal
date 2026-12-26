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

// Touch starts may still be page scrolls. Only lift a paper after a horizontal start.
const garden = $(".garden");
let above = 1;
const offsets = new Map();
let grab;

function finishDrag(cancelled) {
  if (!grab) return;
  const { paper, id, translate, rank, moved, offset } = grab;
  grab = null;
  if (cancelled) {
    paper.style.translate = translate;
    paper.style.zIndex = rank;
    garden.classList.toggle("moved", moved);
  } else if (offset) {
    offsets.set(paper, offset);
  }
  paper.classList.remove("held");
  if (paper.hasPointerCapture(id)) paper.releasePointerCapture(id);
}

const papers = $$(".paper");
for (const paper of papers) {
  paper.onpointerdown = (event) => {
    if (grab || event.button || !event.isPrimary) return;
    const box = paper.getBoundingClientRect(),
      room = garden.getBoundingClientRect();
    grab = {
      paper,
      id: event.pointerId,
      x: event.clientX,
      y: event.clientY,
      minX: room.left - box.left,
      maxX: room.right - box.right,
      minY: room.top - box.top,
      maxY: room.bottom - box.bottom,
      translate: paper.style.translate,
      rank: paper.style.zIndex,
      moved: garden.classList.contains("moved"),
    };
    paper.setPointerCapture(event.pointerId);
    if (event.pointerType !== "touch") lift();
  };
  function lift() {
    paper.style.zIndex = ++above;
    paper.classList.add("held");
  }
  paper.onpointermove = (event) => {
    if (grab?.id !== event.pointerId || !paper.hasPointerCapture(event.pointerId)) return;
    const dx = event.clientX - grab.x,
      dy = event.clientY - grab.y;
    if (!paper.classList.contains("held")) {
      if (Math.max(Math.abs(dx), Math.abs(dy)) < 8) return;
      if (Math.abs(dy) >= Math.abs(dx)) return finishDrag(true);
      lift();
    }
    const start = offsets.get(paper) ?? { x: 0, y: 0 };
    const x = start.x + Math.min(grab.maxX, Math.max(grab.minX, dx));
    const y = start.y + Math.min(grab.maxY, Math.max(grab.minY, dy));
    grab.offset = { x, y };
    paper.style.translate = `${x}px ${y}px`;
    garden.classList.add("moved");
  };
  paper.onpointerup = (event) => {
    if (grab?.id === event.pointerId) finishDrag(false);
  };
  paper.onpointercancel = paper.onlostpointercapture = (event) => {
    if (grab?.id === event.pointerId) finishDrag(true);
  };
}
window.addEventListener("keydown", (event) => {
  if (event.key === "Escape") finishDrag(true);
});
window.addEventListener("blur", () => finishDrag(true));

// Offsets belong to one layout. Reset on rotation or resize, even in mid-drag.
new ResizeObserver(() => {
  finishDrag(true);
  if (above === 1) return;
  offsets.clear();
  for (const paper of papers) {
    paper.style.translate = "";
    paper.style.zIndex = "";
  }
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
  // Lazy, so the garden at the top loads first. Once this section's own picture is in, the others follow, so choosing
  // one shows it at once.
  const shown = images.find((image) => !image.hidden);
  const others = () => images.forEach((image) => (image.loading = "eager"));
  if (shown.naturalWidth) others();
  else shown.addEventListener("load", others, { once: true });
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
