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
  const screen = $(".screen", $(section)),
    buttons = $$("[data-show]", $(section)),
    images = $$("img", screen);
  let chosen;
  const reveal = (index) => {
    images.forEach((image, i) => (image.hidden = i !== index));
    screen.removeAttribute("aria-busy");
  };
  // The button answers at once. A picture that's in stays, dimmed, until the chosen one is: never an empty frame
  // between two of them. While none is in there's nothing to keep.
  const choose = (index) => {
    chosen = index;
    buttons.forEach((button, i) => button.setAttribute("aria-pressed", String(i === index)));
    const kept = images.some((image) => !image.hidden && image.naturalWidth);
    if (images[index].naturalWidth || !kept) reveal(index);
    else screen.setAttribute("aria-busy", "true");
  };
  // Lazy, so the garden at the top loads first. Once the page has loaded (the garden with it) and a picture of this
  // section is in, or can't be, the others follow, so choosing one shows it at once.
  const others = () => {
    if (document.readyState !== "complete") return addEventListener("load", others, { once: true });
    images.forEach((image) => (image.loading = "eager"));
  };
  // Only the latest choice is shown, however late the others come in. One that can't load shows its words instead.
  images.forEach((image, index) => {
    image.onload = image.onerror = () => {
      if (index === chosen) reveal(index);
      others();
    };
  });
  // A link opens on its own example, whichever the page came with.
  const asked = new URLSearchParams(location.search).get(name);
  const first = Math.max(
    0,
    buttons.findIndex((button) => button.dataset.show === asked),
  );
  reveal(first);
  choose(first);
  if (images[first].naturalWidth) others();
  buttons.forEach((button, index) => {
    button.onclick = () => {
      const image = images[index];
      image.loading = "eager";
      if (image.complete && !image.naturalWidth) image.src = image.src; // it failed: asked for again
      choose(index);
      const address = new URL(location);
      if (index) address.searchParams.set(name, button.dataset.show);
      else address.searchParams.delete(name);
      history.replaceState(null, "", address);
    };
  });
}
examplesIn("#notes", "note");
examplesIn("#ai", "ask");
