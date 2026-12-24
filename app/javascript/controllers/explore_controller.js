import { Controller } from "@hotwired/stimulus"
import { Turbo } from "@hotwired/turbo-rails"
import cytoscape from "cytoscape"

import { GraphApiClient } from "graph/api_client"
import { GRAPH_STYLES, LAYOUT_OPTIONS } from "graph/cytoscape_config"
import { Tooltip } from "graph/tooltip"
import { ContextMenuManager } from "graph/context_menu"
import { DragDropManager } from "graph/drag_drop_manager"
import { canvasTheme } from "graph/canvas_theme"
import { submitTurboForm } from "lib/turbo_form"
import { onThemeChange } from "lib/theme"

// An ended relation (R2-3) is history: drawn dashed and faded when "Show ended relations" asks for it.
// Explore's own style; cytoscape_config.js is shared with the MCP Apps view, which has its own.
const ENDED_EDGE_STYLE = { selector: "edge[status = 'ended']", style: { "line-style": "dashed", "opacity": 0.6 } }

// R4-1b: the Topic select's ring (own solid, inherited dashed, only on a fact dotted) and Highlight's dimming.
const TOPIC_RING = { "border-color": "#0ea5e9", "border-opacity": 1 }
const TOPIC_STYLES = [
  { selector: "node.topic-own", style: { ...TOPIC_RING, "border-width": 5, "border-style": "solid" } },
  { selector: "node.topic-inherited", style: { ...TOPIC_RING, "border-width": 5, "border-style": "dashed" } },
  { selector: "node.topic-facts", style: { ...TOPIC_RING, "border-width": 4, "border-style": "dotted" } },
  { selector: ".topic-dim", style: { "opacity": 0.25 } }
]
const TOPIC_MATCHES = { own: "topic-own", inherited: "topic-inherited", facts: "topic-facts" }

const LAYOUTS = {
  cose: LAYOUT_OPTIONS,
  breadthfirst: { name: "breadthfirst", directed: true, padding: 30, spacingFactor: 1.2, animate: false },
  concentric: { name: "concentric", padding: 30, minNodeSpacing: 30, animate: false },
  grid: { name: "grid", padding: 30, avoidOverlap: true, animate: false }
}

// <turbo-stream action="graph_changed"><template>{"removed":[…],"changed":[…]}</template>: sent by
// every Explore edit. The payload is read as text (never markup) and re-sent as `graph:changed`.
Turbo.StreamActions.graph_changed = function () {
  let detail = { removed: [], changed: [] }
  try {
    const parsed = JSON.parse(this.templateContent.textContent || "{}")
    detail = { removed: Array.from(parsed.removed || [], String), changed: Array.from(parsed.changed || [], String) }
  } catch (error) {
    console.error("graph_changed: unreadable payload", error)
  }
  document.dispatchEvent(new CustomEvent("graph:changed", { detail }))
}

// Explore's canvas (UI-4b): owns the Cytoscape instance (`this.cy`, public: the system specs drive
// it), the toolbar's scope, layout, depth, filters, "Show ended relations" and topic (R4-1b), and the entity panel frame. The current
// scope is written to the URL with history.replaceState, so a reload lands on the same view.
//
// Events: dispatches `entity:selected` ({ id }) when a node is selected; `graph:changed` (from
// an edit's Turbo Stream) refetches the scope, keeping the positions of the nodes that remain.
//
// Connects to data-controller="explore"
export default class extends Controller {
  static targets = ["canvas", "panel", "status", "scope", "layout", "depth", "typeFilter", "relationFilter", "showEnded", "topicFilter", "topicMode"]
  static values = {
    readOnly: Boolean, scope: { type: String, default: "root" }, entityId: Number, projectId: Number,
    ids: String, depth: { type: Number, default: 1 }, includeEnded: Boolean, panelUrl: String,
    topic: Number, topicMode: { type: String, default: "highlight" },
    // Operator only (absent for the guest): URL templates for the dialogs and Remove relation.
    newRelationUrl: String, newMoveUrl: String, newMergeUrl: String, relationUrl: String
  }

  connect() {
    this.api = new GraphApiClient()
    this.tooltip = new Tooltip()
    this.contextMenu = new ContextMenuManager({
      select: (id) => this.select(id),
      openNeighbourhood: (id) => this.openNeighbourhood(id),
      editInPanel: (id) => this.#openInPanel(id, "entity-panel-edit"),
      proposeDeletion: (id) => this.#openInPanel(id, "entity-panel-propose-deletion"),
      mergeInto: (id) => this.#openDialog(this.newMergeUrlValue, { SOURCE: id }),
      removeRelation: (edge) => this.#removeRelation(edge)
    }, { readOnly: this.readOnlyValue })
    // Read-only (the guest): no drop menu, dragging only moves a node locally.
    this.dragDrop = this.readOnlyValue ? null : new DragDropManager({
      addRelation: (fromId, toId) => this.#openDialog(this.newRelationUrlValue, { FROM: fromId, TO: toId }),
      move: (nodeId, parentId) => this.#openDialog(this.newMoveUrlValue, { NODE: nodeId, PARENT: parentId }),
      merge: (sourceId, targetId) => this.#openDialog(this.newMergeUrlValue, { SOURCE: sourceId, TARGET: targetId })
    })
    this.hideMenus = () => this.contextMenu.hide()
    document.addEventListener("click", this.hideMenus)
    this.stopThemeWatch = onThemeChange(() => this.cy?.style(this.#styles()))
    this.#syncToolbar()
    this.load()
  }

  disconnect() {
    document.removeEventListener("click", this.hideMenus)
    this.stopThemeWatch?.()
    this.tooltip.hide()
    this.contextMenu.hide()
    this.dragDrop?.hideMenu()
    this.cy?.destroy()
    this.cy = null
  }

  // --- Toolbar ---

  changeScope() {
    const value = this.scopeTarget.value
    if (value.startsWith("project:")) {
      this.scopeValue = "project"
      this.projectIdValue = Number(value.split(":")[1])
    } else {
      this.scopeValue = value
    }
    this.load()
  }

  changeLayout() {
    this.#runLayout(this.cy?.elements())
  }

  changeDepth() {
    this.depthValue = Number(this.depthTarget.value) === 2 ? 2 : 1
    if (this.scopeValue === "entity") this.load()
  }

  // Show ended relations: refetch the scope with or without them.
  toggleEnded() {
    this.includeEndedValue = this.showEndedTarget.checked
    this.load()
  }

  // Topic and its mode (R4-1b): refetch the scope with the label, which the server marks or filters.
  changeTopic() {
    this.topicValue = Number(this.topicFilterTarget.value) || 0
    this.topicModeValue = this.hasTopicModeTarget && this.topicModeTarget.value === "filter" ? "filter" : "highlight"
    this.load()
  }

  // Hides nodes of other types and edges of other relation types, locally (no request).
  applyFilters() {
    if (!this.cy) return
    const type = this.typeFilterTarget.value
    const relation = this.relationFilterTarget.value
    this.cy.batch(() => {
      this.cy.nodes().forEach((node) => node.style("display", !type || node.data("type") === type ? "element" : "none"))
      this.cy.edges().forEach((edge) => {
        const shown = (!relation || edge.data("label") === relation) && !edge.hasClass("hidden-relation")
        edge.style("display", shown ? "element" : "none")
      })
    })
  }

  fit() {
    this.cy?.fit(undefined, 30)
  }

  // --- Selection and navigation ---

  select(id) {
    if (!id) return
    this.cy?.nodes().unselect()
    this.cy?.$id(String(id)).select()
    if (this.hasPanelTarget && this.panelUrlValue) {
      this.panelTarget.src = this.panelUrlValue.replace("ENTITY_ID", encodeURIComponent(String(id)))
    }
    this.dispatch("selected", { prefix: "entity", detail: { id: String(id) } })
  }

  openNeighbourhood(id) {
    this.scopeValue = "entity"
    this.entityIdValue = Number(id)
    this.load()
  }

  // --- Data ---

  async load() {
    this.#syncToolbar()
    this.#writeUrl()
    const data = await this.#fetch()
    if (data) this.#render(data)
  }

  // graph:changed: refetch the current scope; the nodes that remain keep their positions.
  async refresh(event) {
    const removed = new Set((event?.detail?.removed || []).map(String))
    if (this.scopeValue === "entity" && removed.has(String(this.entityIdValue))) {
      const changed = (event.detail.changed || []).map(String)
      if (changed[0]) this.entityIdValue = Number(changed[0])
    }
    const data = await this.#fetch()
    if (!data) return
    if (!this.cy) return this.#render(data)

    const positions = new Map()
    this.cy.nodes().forEach((node) => { if (!removed.has(node.id())) positions.set(node.id(), { ...node.position() }) })
    const selected = this.cy.nodes(":selected").map((node) => node.id())
    this.cy.batch(() => {
      this.cy.elements().remove()
      this.cy.add(data.elements)
    })
    this.cy.nodes().forEach((node) => {
      const kept = positions.get(node.id())
      if (kept) node.position(kept)
      else node.position(this.#nearNeighbour(node, positions))
    })
    selected.forEach((id) => this.cy.$id(id).select())
    this.applyFilters()
    this.#applyTopic(data)
    this.#showTruncation(data)
  }

  // Only the latest request renders: an older answer arriving late is dropped (null).
  async #fetch() {
    const ticket = this.requestSeq = (this.requestSeq || 0) + 1
    this.#setStatus("")
    try {
      const data = await this.api.fetchGraphData({
        scope: this.scopeValue, entityId: this.entityIdValue || null, projectId: this.projectIdValue || null,
        ids: this.idsValue || null, depth: this.depthValue, includeEnded: this.includeEndedValue,
        topic: this.topicValue || null, topicMode: this.topicModeValue
      })
      return ticket === this.requestSeq ? data : null
    } catch (error) {
      if (ticket !== this.requestSeq) return null
      console.error("Could not load the graph:", error)
      this.#setStatus("The graph couldn't be loaded. Try again, or pick another scope.", true)
      return null
    }
  }

  #render(data) {
    this.tooltip.hide()
    this.contextMenu.hide()
    this.cy?.destroy()
    this.cy = cytoscape({ container: this.canvasTarget, elements: data.elements, style: this.#styles(), layout: { name: "preset" } })
    this.#bindEvents()
    this.dragDrop?.initialize(this.cy, this.canvasTarget)
    this.#runLayout(this.cy.elements())
    this.applyFilters()
    this.#applyTopic(data)
    this.#showTruncation(data)
  }

  // The shared shapes, then the page's colors, then Explore's own marks, which win over both.
  #styles() {
    return [...GRAPH_STYLES, ...canvasTheme(), ENDED_EDGE_STYLE, ...TOPIC_STYLES]
  }

  // Rings the nodes the server marked with topic_match; with Highlight, dims the others and their edges.
  #applyTopic(data) {
    if (!this.cy) return
    const topic = data?.topic
    this.cy.batch(() => {
      this.cy.elements().removeClass("topic-own topic-inherited topic-facts topic-dim")
      if (!topic) return
      const highlight = topic.mode !== "filter"
      this.cy.nodes().forEach((node) => {
        const ring = TOPIC_MATCHES[node.data("topic_match")]
        if (ring) node.addClass(ring)
        else if (highlight) node.addClass("topic-dim")
      })
      if (highlight) this.cy.edges().forEach((edge) => { if (edge.source().hasClass("topic-dim") || edge.target().hasClass("topic-dim")) edge.addClass("topic-dim") })
    })
    const count = Number(topic?.matched || 0).toLocaleString("en-US")
    if (topic) this.#setStatus(`${count} ${count === "1" ? "entity carries" : "entities carry"} \u201c${topic.label}\u201d (own, inherited or on a fact).`)
  }

  #runLayout(elements) {
    if (!this.cy || !elements) return
    const name = this.hasLayoutTarget ? this.layoutTarget.value : "cose"
    try {
      elements.layout({ ...(LAYOUTS[name] || LAYOUT_OPTIONS) }).run()
    } catch (error) {
      console.error("Layout failed:", error)
      this.#setStatus("The layout failed; the graph is shown as loaded.", true)
    }
  }

  // A new node goes next to a neighbour that kept its position (or the middle of the view).
  #nearNeighbour(node, positions) {
    const anchor = node.neighborhood("node").toArray().find((other) => positions.has(other.id()))
    const base = anchor ? positions.get(anchor.id()) : { x: this.cy.width() / 2, y: this.cy.height() / 2 }
    return { x: base.x + 40 + Math.random() * 40, y: base.y + 40 + Math.random() * 40 }
  }

  #bindEvents() {
    this.cy.on("mouseover", "node", (event) => {
      event.target.addClass("hovered")
      this.tooltip.show(event.target, event.renderedPosition || event.position, this.canvasTarget.getBoundingClientRect())
    })
    this.cy.on("mouseout", "node", (event) => {
      event.target.removeClass("hovered")
      this.tooltip.hide()
    })
    this.cy.on("tap", "node", (event) => this.select(event.target.id()))
    this.cy.on("dbltap", "node", (event) => this.openNeighbourhood(event.target.id()))
    this.cy.on("cxttap", "node", (event) => this.contextMenu.showNodeMenu(event, this.cy))
    this.cy.on("cxttap", "edge", (event) => this.contextMenu.showEdgeMenu(event, this.cy))
    this.cy.on("tap", (event) => { if (event.target === this.cy) this.contextMenu.hide() })
  }

  // Opens the panel, then the given section of it (an edit form) once the frame has loaded.
  #openInPanel(id, testid) {
    if (!this.hasPanelTarget) return
    this.panelTarget.addEventListener("turbo:frame-load", () => {
      const section = this.panelTarget.querySelector(`[data-testid="${testid}"]`)
      if (section) {
        section.open = true
        section.querySelector("input, textarea, select")?.focus()
      }
    }, { once: true })
    this.select(id)
  }

  // Loads a server-rendered dialog (type picker, move card, merge dialog) into the dialog frame.
  #openDialog(template, replacements) {
    const frame = document.getElementById("explore-dialog")
    if (!template || !frame) return
    let url = template
    if (!("TARGET" in replacements)) url = url.replace(/[?&]target_id=TARGET/, "")
    Object.entries(replacements).forEach(([key, value]) => { url = url.replace(key, encodeURIComponent(String(value))) })
    frame.src = url
  }

  #removeRelation(edge) {
    if (!this.relationUrlValue || !edge.relation_id) return
    const label = `${edge.from_entity_name || edge.source} ${edge.label} ${edge.to_entity_name || edge.target}`
    submitTurboForm(this.relationUrlValue.replace("RELATION", encodeURIComponent(String(edge.relation_id))), "delete", {},
      { confirm: `Remove the relation \u201c${label}\u201d? You can undo it from the toast.` })
  }

  #showTruncation(data) {
    if (data.truncated) {
      const shown = data.elements.filter((element) => element.group === "nodes").length
      const total = Number(data.total).toLocaleString("en-US")
      this.#setStatus(`Showing ${shown.toLocaleString("en-US")} of ${data.total_is_minimum ? "at least " : ""}${total} entities; pick a project to see the rest.`)
    }
  }

  #setStatus(message, error = false) {
    if (!this.hasStatusTarget) return
    this.statusTarget.textContent = message
    this.statusTarget.classList.toggle("explore-status--error", error)
  }

  #syncToolbar() {
    if (!this.hasScopeTarget) return
    const value = this.scopeValue === "project" ? `project:${this.projectIdValue}` : this.scopeValue
    const option = Array.from(this.scopeTarget.options).find((candidate) => candidate.value === value)
    if (option) {
      option.disabled = false
      this.scopeTarget.value = value
    }
    if (this.hasDepthTarget) this.depthTarget.value = String(this.depthValue)
    if (this.hasShowEndedTarget) this.showEndedTarget.checked = this.includeEndedValue
    if (this.hasTopicFilterTarget) this.topicFilterTarget.value = this.topicValue ? String(this.topicValue) : ""
    if (this.hasTopicModeTarget) this.topicModeTarget.value = this.topicModeValue
  }

  #writeUrl() {
    const params = new URLSearchParams()
    if (this.scopeValue === "full") params.set("scope", "full")
    if (this.scopeValue === "project" && this.projectIdValue) params.set("project_id", this.projectIdValue)
    if (this.scopeValue === "entity" && this.entityIdValue) {
      params.set("entity_id", this.entityIdValue)
      if (this.depthValue === 2) params.set("depth", "2")
    }
    if (this.scopeValue === "search" && this.idsValue) params.set("ids", this.idsValue)
    if (this.includeEndedValue) params.set("ended", "1")
    if (this.topicValue) {
      params.set("topic", this.topicValue)
      if (this.topicModeValue === "filter") params.set("topic_mode", "filter")
    }
    const query = params.toString()
    window.history.replaceState(window.history.state, "", window.location.pathname + (query ? "?" + query : ""))
  }
}
