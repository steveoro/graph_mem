import { Controller } from "@hotwired/stimulus"

// The info tooltip of a Settings field (SettingsFieldsHelper#settings_field_tip): shown on hover and on
// keyboard focus, pinned open by a click or tap, hidden by Escape, on blur and by a click elsewhere.
// The tip stays in the DOM (only `hidden` changes), so the button's aria-describedby always reads it.
// It opens below the button, or above it (`system-info__tip--above`) when it doesn't fit below inside the
// window but does above: a long tip on a tab's last field would otherwise run past the end of the page.
export default class extends Controller {
  static targets = ["button", "tip"]

  show() { this.#set(true) }

  hide() {
    this.pinned = false
    this.#set(false)
  }

  leave() {
    if (!this.pinned) this.#set(false)
  }

  toggle() {
    this.pinned = !this.pinned
    this.#set(this.pinned)
  }

  outside(event) {
    if (!this.element.contains(event.target)) this.hide()
  }

  #set(open) {
    this.tipTarget.hidden = !open
    this.buttonTarget.setAttribute("aria-expanded", String(open))
    if (open) this.#place()
  }

  // Measured below first, so a tip that fits there always opens there. The tip is placed against its
  // containing block (the field's label row, `position: relative`), which can be taller than the button,
  // so the room is measured from that row.
  #place() {
    const tip = this.tipTarget
    tip.classList.remove("system-info__tip--above")
    const anchor = (tip.offsetParent || this.buttonTarget).getBoundingClientRect()
    const height = tip.getBoundingClientRect().height
    const gap = 8
    const fitsBelow = anchor.bottom + gap + height <= window.innerHeight
    const fitsAbove = anchor.top - gap - height >= 0
    if (!fitsBelow && fitsAbove) tip.classList.add("system-info__tip--above")
  }
}
