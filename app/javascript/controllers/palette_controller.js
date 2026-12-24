import { Controller } from "@hotwired/stimulus"
import { el } from "lib/dom"

const ENTITY_MIN_LENGTH = 2
const ENTITY_DELAY_MS = 200

// The command palette (ui/_palette): Ctrl+K or Cmd+K opens a <dialog> with one field and a list of links:
// the sidebar's pages (so each role finds what it can open), the saved searches, then entities by name from the
// Search page's own endpoint. Arrows move, Enter follows the link, Esc closes. It never changes anything.
// Focus stays in the field; the option the keys act on is its aria-activedescendant.
export default class extends Controller {
  static targets = ["input", "list", "status"]
  static values = { searchUrl: String, savedUrl: String, text: Object }

  disconnect() {
    this.#stopSearch()
  }

  toggle(event) {
    if (event.key?.toLowerCase() !== "k" || !(event.ctrlKey || event.metaKey) || event.altKey || event.shiftKey) return
    // One modal at a time: another open dialog keeps the keyboard.
    const open = document.querySelector("dialog[open]")
    if (open && open !== this.element) return

    event.preventDefault()
    if (open) this.element.close()
    else this.#open()
  }

  filter() {
    this.#stopSearch()
    this.entities = []
    const searching = this.#query().length >= ENTITY_MIN_LENGTH
    // What the status says about the entity search, whichever list is drawn meanwhile.
    this.note = searching ? this.textValue.searching : null
    this.#render({ keepActive: false })
    if (searching) this.timer = setTimeout(() => this.#searchEntities(), ENTITY_DELAY_MS)
  }

  key(event) {
    if (event.isComposing) return
    const step = { ArrowDown: 1, ArrowUp: -1 }[event.key]
    if (step) {
      event.preventDefault()
      this.#activate(this.active + step)
    } else if (event.key === "Enter") {
      event.preventDefault()
      this.#options()[this.active]?.click()
    }
  }

  // A click, or Enter: the link does the rest. With a modifier it opens elsewhere, and the palette stays.
  follow(event) {
    if (!(event.ctrlKey || event.metaKey || event.shiftKey)) this.element.close()
  }

  point(event) {
    this.#activate(this.#options().indexOf(event.currentTarget), { scroll: false })
  }

  closed() {
    this.#stopSearch()
    this.listTarget.replaceChildren()
  }

  #open() {
    this.pages = this.#sidebarPages()
    this.saved ??= []
    this.entities = []
    this.inputTarget.value = ""
    this.element.showModal()
    this.inputTarget.focus()
    this.#render({ keepActive: false })
    this.#loadSaved()
  }

  #sidebarPages() {
    return [...document.querySelectorAll(".ui-sidebar__list")].flatMap((list) => {
      const heading = list.previousElementSibling
      const group = heading?.classList.contains("ui-sidebar__heading") ? heading.textContent.trim() : ""
      return [...list.querySelectorAll("a.ui-sidebar__link")].map((link) => ({
        label: link.querySelector(".ui-sidebar__label").textContent.trim(), detail: group, path: link.getAttribute("href"),
        turbo: link.dataset.turbo // Mission Control and the API docs have layouts of their own
      }))
    })
  }

  async #loadSaved() {
    const saved = await this.#fetchJson(this.savedUrlValue)
    if (!Array.isArray(saved) || !this.element.open) return
    this.saved = saved.map(({ name, path }) => ({ label: name, detail: "", path }))
    this.#render({ keepActive: true })
  }

  async #searchEntities() {
    const url = new URL(this.searchUrlValue, window.location.href)
    url.searchParams.set("q", this.#query())
    const request = this.request = new AbortController()
    const found = await this.#fetchJson(url, request.signal)
    if (request !== this.request) return // typed on, or closed, since

    this.note = found ? null : this.textValue.failed
    this.entities = (found?.results || []).map(({ name, type, project, path }) => ({
      label: name, detail: [type, project].filter(Boolean).join(" · "), path
    }))
    this.#render({ keepActive: true })
  }

  // @returns {Promise<Object|null>} null when the answer isn't the JSON asked for (signed out, too many searches)
  async #fetchJson(url, signal) {
    try {
      const response = await fetch(url, { headers: { Accept: "application/json" }, signal })
      return response.ok ? await response.json() : null
    } catch {
      return null
    }
  }

  #stopSearch() {
    clearTimeout(this.timer)
    this.request?.abort()
    this.request = null
    this.note = null
  }

  #render({ keepActive }) {
    const before = keepActive ? this.#options()[this.active]?.getAttribute("href") : null
    const words = this.#query().toLowerCase().split(/\s+/).filter(Boolean)
    const matching = (items) => items.filter(({ label, detail }) => {
      const text = `${label} ${detail}`.toLowerCase()
      return words.every((word) => text.includes(word))
    })
    const groups = [["pages", matching(this.pages)], ["saved", matching(this.saved)], ["entities", this.entities]]
    this.listTarget.replaceChildren(...groups.filter(([, items]) => items.length > 0).map(([name, items]) => this.#group(name, items)))
    const options = this.#options()
    options.forEach((option, index) => { option.id = `palette-option-${index}` })
    this.statusTarget.textContent = this.note ?? (options.length > 0 ? "" : this.textValue.empty)
    this.#activate(Math.max(options.findIndex((option) => option.getAttribute("href") === before), 0))
  }

  #group(name, items) {
    const headingId = `palette-group-${name}`
    return el("div", { role: "group", "aria-labelledby": headingId },
      el("div", { className: "palette__heading", id: headingId }, this.textValue[name]),
      ...items.map((item) => el("a", {
        className: "palette__option", role: "option", href: item.path, tabIndex: -1, "data-turbo": item.turbo,
        "data-testid": "palette-option", "data-action": "palette#follow pointermove->palette#point"
      }, el("span", { className: "palette__label" }, item.label), el("span", { className: "palette__detail" }, item.detail))))
  }

  // Marks the option the keys act on; past either end it wraps.
  #activate(index, { scroll = true } = {}) {
    const options = this.#options()
    this.active = options.length > 0 ? (index + options.length) % options.length : 0
    options.forEach((option, position) => option.setAttribute("aria-selected", String(position === this.active)))
    const active = options[this.active]
    if (active) this.inputTarget.setAttribute("aria-activedescendant", active.id)
    else this.inputTarget.removeAttribute("aria-activedescendant")
    if (scroll) active?.scrollIntoView({ block: "nearest" })
  }

  #options() {
    return [...this.listTarget.querySelectorAll("[role='option']")]
  }

  #query() {
    return this.inputTarget.value.trim()
  }
}
