// Explore's only server call from JavaScript (UI-4b): the graph read. Edits never go through
// here; they are server-rendered forms (and lib/turbo_form.js for Remove relation).
export class GraphApiClient {
  // scope: root | full | project | entity | search. Returns { elements, options[, truncated, total] }.
  // includeEnded: ended relations too (R2-3), drawn dashed; left out otherwise.
  // topic, topicMode (R4-1b): a label id; nodes carrying it get topic_match, and "filter" keeps only those.
  async fetchGraphData({ scope = 'root', entityId = null, projectId = null, ids = null, depth = 1, includeEnded = false,
                         topic = null, topicMode = 'highlight' } = {}) {
    const params = new URLSearchParams();

    if (scope === 'search' && ids) {
      params.set('ids', ids);
    } else if (scope === 'project' && projectId) {
      params.set('project_id', projectId);
    } else if (scope === 'entity' && entityId) {
      params.set('entity_id', entityId);
      params.set('depth', depth === 2 ? '2' : '1');
    } else if (scope !== 'full') {
      params.set('root_only', 'true');
    }
    if (includeEnded) params.set('include_ended', '1');
    if (topic) {
      params.set('topic', topic);
      params.set('topic_mode', topicMode === 'filter' ? 'filter' : 'highlight');
    }

    const query = params.toString();
    const response = await fetch('/api/v1/graph_data' + (query ? '?' + query : ''), {
      headers: { Accept: 'application/json' }
    });
    if (!response.ok) throw new Error('HTTP ' + response.status);
    return response.json();
  }
}
