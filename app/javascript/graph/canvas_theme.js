import { tokenColors } from "lib/theme"

// Explore's colors, from the page's tokens. They follow GRAPH_STYLES (cytoscape_config.js), which the
// MCP Apps view shares and draws in its host's theme.
const TYPE_FILLS = { Project: "warn", Task: "accent", Issue: "danger" }

// @returns {Array<Object>} Cytoscape style rules for the current theme
export function canvasTheme() {
  const colors = tokenColors(["text-muted", "on-fill", ...Object.values(TYPE_FILLS)])
  const fill = (name) => ({ "background-color": colors[name], "text-outline-color": colors[name] })
  return [
    { selector: "node", style: { ...fill("text-muted"), "color": colors["on-fill"] } },
    ...Object.entries(TYPE_FILLS).map(([type, name]) => ({ selector: `node[type="${type}"]`, style: fill(name) })),
    { selector: "edge", style: {
      "line-color": colors["text-muted"], "target-arrow-color": colors["text-muted"], "line-opacity": 0.45, "color": colors["text-muted"]
    } }
  ]
}
