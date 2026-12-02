// Loaded in <head>, before anything is drawn, so nothing flashes or moves once the page is up: light or dark (the
// visitor's choice, else their system's), and whether the visitor is on a Mac. styles.css shows the light/dark
// switch once data-theme is set and the line for a visitor not on a Mac under data-mac="no".
;(() => {
  const root = document.documentElement
  let chosen = null
  try {
    chosen = localStorage.getItem('petal-theme')
  } catch {}
  root.dataset.theme =
    chosen === 'light' || chosen === 'dark' ? chosen : matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'

  // An iPad says it is a Mac; it is the one with a touch screen.
  const platform = (navigator.userAgentData && navigator.userAgentData.platform) || navigator.platform || ''
  root.dataset.mac = /mac/i.test(platform) && !(navigator.maxTouchPoints > 1) ? 'yes' : 'no'
})()
