// The page's theme: the system's, or the one chosen in the sidebar and kept in this browser's
// localStorage. The CSS does the drawing (`light-dark()` tokens, `data-theme` on <html>);
// layouts/_head sets a stored theme before the first paint, with the same key.
export const THEME_KEY = "graph_mem.theme"

const CHANGED = "theme:changed"
const CHOICES = ["light", "dark"]

// @returns {string} "light", "dark", or "system" when none was chosen
export function storedTheme() {
  try {
    const theme = localStorage.getItem(THEME_KEY)
    return CHOICES.includes(theme) ? theme : "system"
  } catch {
    return "system"
  }
}

// Shows a theme in this page; does nothing when the page shows it already.
// @param {string} theme "system", "light" or "dark"
export function showTheme(theme) {
  const next = CHOICES.includes(theme) ? theme : undefined
  if (document.documentElement.dataset.theme === next) return
  if (next) document.documentElement.dataset.theme = next
  else delete document.documentElement.dataset.theme
  window.dispatchEvent(new CustomEvent(CHANGED))
}

// Shows a theme and keeps it for the next pages. @param {string} theme "system", "light" or "dark"
export function chooseTheme(theme) {
  try {
    if (CHOICES.includes(theme)) localStorage.setItem(THEME_KEY, theme)
    else localStorage.removeItem(THEME_KEY)
  } catch {
    // No storage: the choice lasts until the next page.
  }
  showTheme(theme)
}

// Calls back when the page's colors change, by the switch or by the system.
// @returns {Function} call it to stop
export function onThemeChange(callback) {
  const system = window.matchMedia("(prefers-color-scheme: dark)")
  window.addEventListener(CHANGED, callback)
  system.addEventListener("change", callback)
  return () => {
    window.removeEventListener(CHANGED, callback)
    system.removeEventListener("change", callback)
  }
}

// A canvas can't read CSS variables or light-dark(): resolves tokens to the page's rgb() colors.
// @param {string[]} names without the prefix, e.g. ["text-muted"] for --color-ui-text-muted
// @returns {Object<string, string>} name => "rgb(…)"
export function tokenColors(names) {
  const probe = document.createElement("span")
  probe.hidden = true
  document.body.append(probe)
  const colors = Object.fromEntries(names.map((name) => {
    probe.style.color = `var(--color-ui-${name})`
    return [name, getComputedStyle(probe).color]
  }))
  probe.remove()
  return colors
}
