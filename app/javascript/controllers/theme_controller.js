import { Controller } from "@hotwired/stimulus"
import { chooseTheme, showTheme, storedTheme } from "lib/theme"

// The theme switch in the sidebar: one radio button each for System, Light and Dark.
// Another tab's choice arrives as a `storage` event (sync).
export default class extends Controller {
  static targets = ["option"]

  connect() {
    this.#check(storedTheme())
  }

  choose(event) {
    chooseTheme(event.currentTarget.value)
  }

  sync() {
    showTheme(storedTheme())
    this.#check(storedTheme())
  }

  #check(theme) {
    this.optionTargets.forEach((option) => { option.checked = option.value === theme })
  }
}
