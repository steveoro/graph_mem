import { Controller } from "@hotwired/stimulus"
import { chooseTheme, showTheme, storedTheme } from "lib/theme"

// The theme switch in the sidebar: one radio button each for System, Light and Dark.
// Another tab's choice arrives as a `storage` event. A page without the switch (sign-in) misses it,
// and Turbo keeps <html> from page to page, so connecting shows the stored theme too.
export default class extends Controller {
  static targets = ["option"]

  connect() {
    this.sync()
  }

  choose(event) {
    chooseTheme(event.currentTarget.value)
  }

  sync() {
    const theme = storedTheme()
    showTheme(theme)
    this.optionTargets.forEach((option) => { option.checked = option.value === theme })
  }
}
