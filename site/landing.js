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

const film = $("dialog"),
  player = $("video");
$("#watch").onclick = (event) => {
  if (!film.showModal) return;
  event.preventDefault();
  film.showModal();
  player.play().catch(() => {});
};
$(".close", film).onclick = () => film.close();
film.onclick = (e) => {
  if (e.target === film) film.close();
};
film.onclose = () => player.pause();

// Sample app actions show local illustrations only.
const examples = {
  finder: ["Finder", "Keep a folder in the dock and open its files from there."],
  browser: ["Browser", "Keep websites in the dock beside your apps."],
  mail: ["Mail", "Drop a note on Mail to make it a draft."],
  calendar: ["Calendar", "Drop a note on Calendar to make it an event."],
  music: ["Music", "See what’s playing and each open window.", "preview-music"],
  notes: ["Petal Notes", "Drag a note off the pad onto a tab, a PDF or a chat.", "hero-dentist"],
  ai: ["Petal AI", "Ask Petal AI to do something in your apps. Escape stops it.", "card-use"],
  trash: ["Trash", "Drag files here to move them to the Trash."],
};
const panel = $(".pop"),
  dock = $(".playground");
let active;
function hidePreview(restoreFocus = false) {
  if (!active) return;
  active.setAttribute("aria-expanded", "false");
  panel.hidden = true;
  if (restoreFocus) active.focus();
  active = null;
}
for (const b of $$("[data-demo]")) {
  b.setAttribute("aria-expanded", "false");
  b.onclick = () => {
    if (active === b) return hidePreview();
    hidePreview();
    const [name, info, image] = examples[b.dataset.demo];
    $(".pop h3").textContent = name;
    $(".pop p").textContent = info;
    const sample = $(".example");
    sample.hidden = !image;
    if (image) sample.src = "assets/" + image + ".webp";
    active = b;
    active.setAttribute("aria-expanded", "true");
    panel.hidden = false;
  };
}
$(".pop .close").onclick = () => hidePreview(true);
document.addEventListener("click", (e) => {
  if (!dock.contains(e.target)) hidePreview();
});
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape") hidePreview(true);
});
dock.addEventListener("focusout", (e) => {
  if (e.relatedTarget && !dock.contains(e.relatedTarget)) hidePreview();
});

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
