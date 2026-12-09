// What the page does beyond reading and downloading, which need none of this: the light/dark switch (theme.js
// applied the choice, and marked a visitor not on a Mac, before the first paint), the install line's Copy button,
// the dot under the dock's tile for where you are, views rising in once, and the film's play button.
;(() => {
  'use strict'
  const root = document.documentElement

  const toggles = document.querySelectorAll('[data-toggle-theme]')
  const showTheme = () => {
    const dark = root.dataset.theme === 'dark'
    for (const button of toggles) {
      button.setAttribute('aria-pressed', String(dark))
      button.setAttribute('aria-label', dark ? 'Switch to light appearance' : 'Switch to dark appearance')
    }
  }
  for (const button of toggles) {
    button.addEventListener('click', () => {
      root.dataset.theme = root.dataset.theme === 'dark' ? 'light' : 'dark'
      try {
        localStorage.setItem('petal-theme', root.dataset.theme)
      } catch {}
      showTheme()
    })
  }
  showTheme()

  if (navigator.clipboard) {
    for (const button of document.querySelectorAll('[data-copy]')) {
      button.hidden = false
      button.addEventListener('click', async () => {
        try {
          await navigator.clipboard.writeText(button.parentElement.querySelector('code').textContent)
          button.textContent = 'Copied'
          setTimeout(() => (button.textContent = 'Copy'), 1400)
        } catch {}
      })
    }
  }

  // The dot under a tile, as under a running app: the last part of the page whose top has passed mid-screen.
  const tiles = [...document.querySelectorAll('.dock a[href^="#"]')]
  const parts = tiles.map((tile) => document.querySelector(tile.getAttribute('href')))
  const mark = () => {
    if (!tiles.length) return
    const line = window.innerHeight * 0.5
    let current = 0
    parts.forEach((part, i) => {
      if (part && part.getBoundingClientRect().top <= line) current = i
    })
    tiles.forEach((tile, i) => {
      if (i === current) tile.setAttribute('aria-current', 'true')
      else tile.removeAttribute('aria-current')
    })
  }

  // Views rise in once as they enter. Fast scrolls and anchor jumps sweep everything at or above the viewport so
  // nothing can ever stay stuck at opacity: 0.
  let sweep = () => {}
  const reveals = [...document.querySelectorAll('.reveal')]
  if (reveals.length && 'IntersectionObserver' in window && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
    const pending = new Set(reveals)
    const reveal = (el) => {
      if (!pending.has(el)) return
      el.classList.add('seen')
      pending.delete(el)
      seen.unobserve(el)
    }
    const seen = new IntersectionObserver(
      (entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting || entry.boundingClientRect.top <= window.innerHeight + 80) {
            reveal(entry.target)
          }
        }
      },
      { rootMargin: '80px 0px 80px 0px', threshold: 0.01 },
    )
    sweep = () => {
      if (!pending.size) return
      const limit = window.innerHeight + 80
      for (const el of [...pending]) {
        if (el.getBoundingClientRect().top <= limit) reveal(el)
      }
    }
    const revealToHash = (hash) => {
      if (!hash || hash.length < 2) return
      const target = document.querySelector(hash)
      if (!target) return
      const targetBottom = target.getBoundingClientRect().bottom + window.scrollY + window.innerHeight
      for (const el of [...pending]) {
        if (el.getBoundingClientRect().top + window.scrollY <= targetBottom) reveal(el)
      }
    }
    root.classList.add('rises')
    for (const view of reveals) seen.observe(view)
    sweep()
    revealToHash(location.hash)
    window.addEventListener('load', sweep)
    window.addEventListener('hashchange', () => {
      revealToHash(location.hash)
      sweep()
    })
    for (const link of document.querySelectorAll('a[href^="#"]')) {
      link.addEventListener('click', () => revealToHash(link.getAttribute('href')))
    }
  }

  let frame = 0
  const onScroll = () => {
    if (frame) return
    frame = requestAnimationFrame(() => {
      frame = 0
      mark()
      sweep()
    })
  }
  mark()
  document.addEventListener('scroll', onScroll, { passive: true })
  window.addEventListener('resize', onScroll)

  // The film plays only when asked. Until then its poster carries one large button; after, the browser's own controls.
  for (const button of document.querySelectorAll('[data-play]')) {
    const video = button.parentElement.querySelector('video')
    video.controls = false
    button.hidden = false
    button.addEventListener('click', () => {
      video.controls = true
      button.hidden = true
      video.play().catch(() => {})
      video.focus()
    })
  }
})()
