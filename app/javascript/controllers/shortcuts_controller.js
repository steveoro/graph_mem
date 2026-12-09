import { Controller } from "@hotwired/stimulus"

// The app-wide keyboard help: "?" opens the server-rendered <dialog> (ui/_shortcuts), Esc or the
// Close button closes it; the native dialog gives focus back to where it was. Ignores keys typed
// into a field and any modifier but Shift ("?" is matched on event.key, so any layout works).
// The dialog's text comes from the locale: nothing is built here.
export default class extends Controller {
  static targets = ["dialog"]

  open(event) {
    if (event.key !== "?" || event.ctrlKey || event.metaKey || event.altKey) return
    if (this.typing(event.target)) return
    // One modal at a time: another open dialog (Explore's) keeps the keyboard.
    if (document.querySelector("dialog[open]")) return

    event.preventDefault()
    this.dialogTarget.showModal()
  }

  close() {
    this.dialogTarget.close()
  }

  typing(target) {
    return Boolean(target.closest?.("input, textarea, select, [contenteditable='true'], [contenteditable='']"))
  }
}
