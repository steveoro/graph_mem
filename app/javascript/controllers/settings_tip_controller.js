import { Controller } from "@hotwired/stimulus"

// The info tooltip of a Settings field (SettingsFieldsHelper#settings_field_tip): shown on hover and on
// keyboard focus, pinned open by a click or tap, hidden by Escape, on blur and by a click elsewhere.
// The tip stays in the DOM (only `hidden` changes), so the button's aria-describedby always reads it.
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
  }
}
