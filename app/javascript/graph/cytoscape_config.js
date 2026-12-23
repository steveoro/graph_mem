export const GRAPH_STYLES = [
  {
    selector: 'node',
    style: {
      'background-color': '#666',
      'label': 'data(label)',
      'padding': '10px',
      'shape': 'round-rectangle',
      'text-valign': 'center',
      'text-halign': 'center',
      'font-size': '10px',
      'color': '#fff',
      'text-outline-width': 2,
      'text-outline-color': '#666'
    }
  },
  {
    // Cytoscape has no :hover (it drops it and matches every node): Explore and the MCP Apps view
    // set this class. Before the focus rule, which wins on the opened node.
    selector: 'node.hovered',
    style: {
      'border-width': 3,
      'border-color': '#64748b',
      'border-opacity': 0.8
    }
  },
  {
    selector: 'edge',
    style: {
      'width': 2,
      'line-color': '#ccc',
      'target-arrow-color': '#ccc',
      'target-arrow-shape': 'triangle',
      'curve-style': 'bezier',
      'label': 'data(label)',
      'font-size': '8px',
      'color': '#555',
      'text-rotation': 'autorotate',
      'text-margin-y': -10
    }
  },
  {
    selector: 'node[type="Project"]',
    style: {
      'background-color': '#f96',
      'text-outline-color': '#f96'
    }
  },
  {
    selector: 'node[type="Task"]',
    style: {
      'background-color': '#9cf',
      'text-outline-color': '#9cf'
    }
  },
  {
    selector: 'node[type="Issue"]',
    style: {
      'background-color': '#f66',
      'text-outline-color': '#f66'
    }
  },
  {
    // [?is_focus] is truthy: the data is a boolean (GraphDataController, the MCP Apps view);
    // [is_focus="true"] compares strictly with the string and never matched it.
    selector: 'node[?is_focus]',
    style: {
      'border-width': 4,
      'border-color': '#ffff00',
      'border-opacity': 1
    }
  },
  {
    selector: 'node.potential-drop-target',
    style: {
      'border-width': 3,
      'border-color': '#28a745',
      'border-opacity': 0.8,
      'background-opacity': 0.8
    }
  }
];

export const LAYOUT_OPTIONS = {
  name: 'cose',
  idealEdgeLength: 100,
  nodeOverlap: 20,
  refresh: 20,
  fit: true,
  padding: 30,
  randomize: false,
  componentSpacing: 100,
  nodeRepulsion: 400000,
  edgeElasticity: 100,
  nestingFactor: 5,
  gravity: 80,
  numIter: 1000,
  initialTemp: 200,
  coolingFactor: 0.95,
  minTemp: 1.0,
  animateFilter: function (_node, _i) { return true; },
  animationDuration: 500,
  animationEasing: undefined,
  animate: true,
  selectionType: 'single',
  wheelSensitivity: 0.1
};
