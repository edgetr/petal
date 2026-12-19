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
  finder: ["Finder", "Keep a favorite folder in the dock and browse it as a stack."],
  browser: ["Browser", "Pin websites beside your apps. A small globe marks each shortcut."],
  mail: ["Mail", "Drop a note on Mail to turn it into a draft. You decide when to send."],
  calendar: ["Calendar", "Drop a note on Calendar to turn a reminder into an event after you confirm."],
  music: [
    "Now playing",
    "Peek at the current track and live window previews without switching apps.",
    "preview-music",
  ],
  notes: [
    "Petal Notes",
    "Tear a note off the pad and stick it to a tab, a PDF or a conversation.",
    "hero-dentist",
  ],
  ai: [
    "Petal AI",
    "Ask your own Claude Code or Codex to handle a task. Press Escape to stop it.",
    "card-use",
  ],
  trash: ["Trash", "Drag files here on your Mac to move them to the Trash."],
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

function examplesIn(section, captions) {
  const container = $(section);
  const buttons = $$("button", container),
    images = $$(".screen img", container);
  buttons.forEach(
    (button, index) =>
      (button.onclick = () => {
        images.forEach((image, i) => {
          image.hidden = i !== index;
          buttons[i].setAttribute("aria-pressed", i === index ? "true" : "false");
        });
        $("figcaption", container).textContent = captions[index];
      }),
  );
}
examplesIn("#notes", [
  "Mark a line on a page and leave a note right beside it.",
  "Keep a detail about Alex, like a birthday or a coffee order, right beside the chat.",
  "Read long documents with your notes in the margin beside each passage.",
  "See all your notes in a grid or on a canvas.",
]);
examplesIn("#ai", [
  "“@Petal bring this back Friday with Slides.” Both pop back up at 9:00.",
  "Petal checks every morning and lets you know when the price falls below your target.",
  "Petal fixes the date picker, runs the tests and puts the pull request link back on your note.",
]);
