# Operator tool telemetry

Use the telemetry dashboard to inspect MCP tool volume, reliability, latency,
client activity, and privacy-safe argument signatures.

## Open the dashboard

1. Sign in at `/operator/login`.
2. Open **Telemetry** (under **System**) in the sidebar.
3. Select a 24-hour, 7-day, 30-day, or 90-day window.
4. Optionally filter by exact tool name, client ID, outcome, or error category.

The summary chips, trend chart, breakdown tables, and invocation list all use
the same filters. Latency percentiles are bounded to the most recent 100,000
matching calls; call and error counts remain exact.

## Reading the metrics

- **Calls** counts tool execution attempts that reached schema validation.
- **Error rate** includes validation and execution errors recorded by the tool
  wrapper.
- **p50/p95** describe recorded execution duration in milliseconds.
- **Result size** is a coarse item/key count, not response bytes.
- **Argument signatures** contain sorted argument names only.

Requests rejected before tool dispatch, including unauthorized calls, are not
part of tool invocation telemetry. The dashboard states this explicitly so its
error rate is not mistaken for an access-control rejection rate.

## Which entities agents read

Since 1.103.0 the table `entity_reads` counts, per entity and day, how often
agents were given it:

- **`returned`**: `search` calls that listed the entity;
- **`opened`**: calls that asked for it by id or name (`get_entities`,
  `traverse_graph`'s start, `find_shortest_path`'s two ends).

An entity counts once per call. Only MCP tool calls that succeeded count, not
the operator's pages or the REST API. The entity panel shows the second one, "Opened by
agents: 12 times in 90 days", once there is something to count. Nothing ranks
by these numbers.

The count is written after the tool has its answer and can't fail or delay it:
an entity that another session is changing at that moment goes uncounted. The
rows are deleted after 400 days, and with their entity (after a merge the
entity that stays keeps its own counts only). They are never exported.

## Privacy

GraphMem never stores argument values in `tool_invocations`. It stores the
client ID, tool name, outcome, duration, result size, optional scope, error
classification, and the list of top-level argument keys. `entity_reads` holds
an entity's id, a date and two totals: no client, no query and no text.

## Retention and pruning

The **Telemetry & retention** tab of System › Settings controls
`tool_invocation_retention_days`. The default is 90 days; set it to `0` to
disable automatic deletion.

Production garbage collection prunes expired telemetry daily. The dashboard
also offers **Prune expired telemetry** when expired rows exist.

## CLI and console equivalents

Run reports through the project RVM gemset:

```bash
DAYS=30 bundle exec rake graph_mem:tool_usage
DAYS=7 bundle exec rake graph_mem:tool_usage
DAYS=all bundle exec rake graph_mem:tool_usage
```

From a Rails console:

```ruby
ToolUsageReport.call(since: 30.days.ago)
ToolTelemetryDashboardSnapshot.call(filters: { since_days: "7", outcome: "error" })
```
