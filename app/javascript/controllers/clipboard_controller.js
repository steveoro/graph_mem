import { Controller } from "@hotwired/stimulus"

// Copy a block's text (Settings › Summaries › Host setup, 2026-12-03): writes the source target's
// text to the clipboard and says so in a notice toast (toast_controller.js removes it). Browsers offer
// the clipboard on https and localhost only, and may refuse it there too: then it selects the text for Ctrl+C.
export default class extends Controller {
  static targets = ["source"]
  static values = { copied: String, failed: String }

  async copy() {
    const text = this.sourceTarget.textContent.trim()
    try {
      if (!navigator.clipboard) throw new Error("no clipboard")
      await navigator.clipboard.writeText(text)
      this.#toast(this.copiedValue)
    } catch {
      this.#select()
      this.#toast(this.failedValue)
    }
  }

  #select() {
    const range = document.createRange()
    range.selectNodeContents(this.sourceTarget)
    const selection = window.getSelection()
    selection.removeAllRanges()
    selection.addRange(range)
  }

  #toast(message) {
    const region = document.getElementById("toasts")
    if (!region || !message) return
    const item = document.createElement("div")
    item.className = "ui-toast ui-toast--notice"
    item.dataset.toastTarget = "item"
    item.dataset.testid = "toast-notice"
    const text = document.createElement("p")
    text.className = "ui-toast__text"
    text.textContent = message
    item.append(text)
    region.append(item)
  }
}
