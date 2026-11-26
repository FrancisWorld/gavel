// Ticks a <time data-ends-at="..."> element down in the browser.
//
// The server renders a correct initial value and re-renders whenever the end time
// changes (anti-snipe extensions), so the hook only has to keep the seconds moving.
// It never announces anything itself: screen readers get updates through the
// aria-live regions on the page, not through a once-a-second ticking label.

const pad = n => String(n).padStart(2, "0")

export function formatRemaining(seconds) {
  if (seconds <= 0) return "Ended"
  const d = Math.floor(seconds / 86400)
  const h = Math.floor((seconds % 86400) / 3600)
  const m = Math.floor((seconds % 3600) / 60)
  const s = seconds % 60
  if (d > 0) return `${d}d ${pad(h)}:${pad(m)}:${pad(s)}`
  if (h > 0) return `${pad(h)}:${pad(m)}:${pad(s)}`
  return `${pad(m)}:${pad(s)}`
}

export const Countdown = {
  mounted() {
    this.start()
  },
  updated() {
    this.start()
  },
  destroyed() {
    this.stop()
  },
  start() {
    this.stop()
    this.endsAt = Date.parse(this.el.dataset.endsAt)
    this.tick()
    this.timer = setInterval(() => this.tick(), 1000)
  },
  stop() {
    if (this.timer) clearInterval(this.timer)
    this.timer = null
  },
  tick() {
    const seconds = Math.ceil((this.endsAt - Date.now()) / 1000)
    this.el.textContent = formatRemaining(seconds)
    this.el.classList.toggle("countdown--urgent", seconds > 0 && seconds <= 60)
    if (seconds <= 0) this.stop()
  }
}
