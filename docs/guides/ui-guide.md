# GraphMem web UI guide

A tour of the web UI for the **operator** (the graph's owner, full access) and the optional **read-only guest**. The text was last checked in full at 1.64.0; later changes are noted where they apply. It covers signing in, the app shell, each section, the guest account and the usual problems.

The screenshots were retaken at 1.92.0 from a test instance with synthetic data (`Alpha Service`, `Beta Service`, `Gamma Queue`, `SynthWidget`, `SynthGadget`). The image files are in [`docs/images/ui/`](../images/ui/).

- [Signing in](#signing-in)
- [The app shell](#the-app-shell)
- [A tour for the operator](#a-tour-for-the-operator)
- [The read-only guest](#the-read-only-guest)
- [Security notes](#security-notes)
- [Troubleshooting](#troubleshooting)

## Signing in

Open `/operator/login`. The operator and the guest use the same form.

![Sign-in page](../images/ui/signin.png)

- **Operator credentials:** `OPERATOR_USERNAME` / `OPERATOR_PASSWORD`, or Rails credentials `operator.username` / `operator.password`. The defaults are `operator` / `changeme`.
  - In production, the login page returns `503` ("Configuration required") until the password is changed from `changeme`.
- **Rate limit:** 10 sign-in attempts per 3 minutes per IP. After that the form answers "Too many sign-in attempts".
- **Session lifetime:**

  | Account | Idle timeout | Absolute timeout |
  |---|---|---|
  | Operator | 24 hours | 7 days |
  | Guest | 2 hours | 24 hours |

  An expired session sends you back to the sign-in page with "Your session has expired". Pages you open while signed out bring you back to that page after sign-in.

## The app shell

Every page sits in the same shell:
- **Sidebar** on the left.
- **Toasts** in the top-right corner. Notices disappear after about 6 seconds; alerts stay until you press **×**.
- **Skip to content** link for keyboard users (press Tab on any page to reveal it).

![Operator shell at 1440 px](../images/ui/operator-shell.png)

The sidebar lists Home, Search and Explore at the top, then three groups (Review & Fix, Projects & Data, System), and highlights the page you're on.

| Section | Item | What it is |
|---|---|---|
| — | **Home** | Status only: the health strip, graph counts, the review digest, jobs, recent changes, MCP clients, and the quick search |
| — | **Search** | Text or vector search over entities |
| — | **Explore** | The interactive graph (Cytoscape) with the entity panel; the operator edits from both |
| Review & Fix | **Review queue** | Suggestions from compaction, scans and the stale-memory scan, grouped and ranked. The badge counts groups needing attention (refreshed every 30 s) |
| Review & Fix | **Scan review** | The same page, project-scan suggestions only |
| Projects & Data | **Projects** | Every Project root with its last scan, last import and pending scan-review groups |
| Projects & Data | **Scans** | The scan history, one form for a normal or guided scan (with a live path check), and a page per scan |
| Projects & Data | **Imports** | Upload a graph_mem-sql script, preview, import; the import history |
| Projects & Data | **Exports** | Export roots as a graph_mem-sql script in the background, with progress and a download; past exports |
| System | **Health** | Every check in words (also `/system/health.json`), and the raw snapshots |
| System | **Settings** | Feature flags, embeddings, summaries, imports, project scans, telemetry & retention, review policies |
| System | **Backups** | Backup settings, a manual run, and restore (type the file name) or delete per file |
| System | **Access** | Operator, guest and MCP token status; the guest toggle and the MCP allowlists |
| System | **Activity** | Every change set, with Undo while it can still be undone |
| System | **Audit log** | Change history for entities, observations and relations |
| System | **Telemetry** | MCP tool volume, errors, latency, and the full MCP clients table |
| System | **Embeddings** | Vector coverage, connection test, backfill, ANN indexes |
| System | **Background jobs** | The compactor, the garbage collector, relation repair and relation types |
| System | **Graph stats** | What the graph holds: totals, facts, projects, entity and relation types, the most connected entities |
| System | **Queue** | Mission Control for the Solid Queue jobs (its own layout) |
| System | **API docs** | Swagger UI for `/api/v1` (its own page) |

The bottom of the sidebar has the **theme** switch, who is signed in, and the **Sign out** button.

**Theme** (1.104.0; needs Chrome or Edge 123, Firefox 120, Safari 17.5 or newer): **System** follows the light or dark setting of your computer, and **Light** or **Dark** keeps one of them. The choice is kept in this browser (its `localStorage`), not in your account: another browser, or the same one after its site data is cleared, starts with **System** again. Other tabs that are open follow at once, and so does Explore's canvas. The sign-in page has no switch and uses the same theme. Mission Control (**Queue**) and the **API docs** have layouts of their own and don't change.

![Home in the dark theme](../images/ui/home-dark.png)

**Small screens.** Below 1024 px the sidebar becomes a top bar. The ☰ button opens and closes the menu, and Escape closes it.

| Menu closed | Menu open |
|---|---|
| ![Top bar, menu closed](../images/ui/small-screen-menu-closed.png) | ![Top bar, menu open](../images/ui/small-screen-menu-open.png) |

### Keyboard shortcuts

Press `?` on any page of the app (signed in or not; the sign-in page excepted) to list the keys that page answers to. The list opens as a dialog: **Esc** or **Close** closes it, and focus goes back to where it was. It has an **Everywhere** section and the page's own:

| Where | Key | What it does |
|---|---|---|
| Everywhere | `?` | Show this help |
| Everywhere | `Ctrl+K` / `⌘K` | Go to a page, a saved search or an entity ([command palette](#the-command-palette), 1.104.0) |
| Everywhere | `Esc` | Close this help or any dialog; closes the navigation menu on a small screen |
| Home | `/` | Focus the quick search |
| Search | `/` | Focus the search box |
| Explore | `Up` / `Down`, `Home` / `End` | Move between the items of an open canvas menu (the right-click menus and the drop menu) |
| Explore | `Enter` / `Space`, `Esc` | Pick the item, close the menu |
| Review | `j` / `k`, `Enter`, `a`, `d`, `s`, `e`, `r`, `x`, `/`, `1` / `2` | As in [Review & Fix](#review--fix) |

Shortcuts don't fire while you type in a field, nor with Ctrl, Alt or Cmd held (the command palette's is the exception); `?` is matched on the character, so it works on any keyboard layout. A page without a section of its own lists only **Everywhere**.

### The command palette

Press `Ctrl+K` (`⌘K` on a Mac) on any page of the app, also while typing in a field (1.104.0). One field finds:
- **Pages**: those of your sidebar, by name or by group ("system").
- **Saved searches**, by name.
- **Entities**, by name or alias, from two characters on: the first 8 results of a Text search, or the entity whose id you type (`#42`). Each opens in Explore.

`Up` / `Down` move, `Enter` or a click opens, `Esc` or the same keys close it. It only opens pages: nothing in it changes anything, and what you type isn't kept.

![The command palette](../images/ui/command-palette.png)

## A tour for the operator

### Home

![Home at 1440 px (synthetic data)](../images/ui/home.png)

Home shows the state of the graph and its services, and changes nothing: its only form is the
**quick search** (press `/` to focus it). Each widget loads on its own, so a slow check (the
embedding service) never holds up the rest, and each links to the page where you act on it.
- **Health strip:** database; embeddings (service reachable, vector search ready); summaries (LLM
  on or off); jobs (failed count, queue latency); last backup; scan mounts; MCP access mode
  (including System › Access additions); guest access. Green means fine, amber means check
  it, red means a problem, grey is a choice rather than a problem. Each pill also says it in words.
- **Saved searches** (1.104.0): a link to each [saved search](#search).
- **Graph:** entities, observations, relations, orphans and embedding coverage.
- **Review digest:** the top 5 groups needing attention, each with **Open** (the same group on
  Review), and the inbox state with the last policy run. There's no approve or dismiss on Home.
  When a verb waits for confirmation or was suspended, one line above them links to the Relation
  vocabulary page (Dream State R3-2).
- **Jobs:** what's running (with live progress) and the last finished or failed jobs.
- **Recent activity:** the last 15 change sets, and whether each can still be undone. **All
  activity** opens System › Activity, where Undo is.
- **Active MCP clients:** a compact list; the full table is on **System › Telemetry**.

The controls that used to be on Home are under **Projects & Data** since 1.62.0 (the Maintenance
hub that held them is gone): **Start / Resume** and
**Pause** for the compactor, **Run now** for the garbage collector, **Repair relation
duplicates** and **Canonicalize relation types** are on **Background jobs**, and the scan form is **Scans › New scan**. The scheduling and the meaning of each counter are in [dream_state.md](../dream_state.md) and
[garbage_collector.md](../garbage_collector.md).

### Search

Search (`/search`, 1.60.0) runs the same search as the agents' MCP `search` tool, so for the same query and filters it lists the same entities in the same order. Every filter lives in the URL: a search can be bookmarked or shared, and Back works. Press `/` to jump to the query box. Type a number (`42` or `#42`) and the page also opens that entity id (see **An id** below).

![Search with a type filter and the entity panel](../images/ui/search.png)

- **Modes:**
  - **Auto** (default): text and semantic ranking together, as agents search.
  - **Text**: names, types and aliases only, with no call to the embedding service.
  - **Semantic**: meaning only, from the embeddings. It's greyed out, with the reason, when vectors aren't available.
  - **Exact**: the name, or one whole alias, equal to the query, by name.
- **Filters** (chips and selects submit straight away):
  - **Project**: that Project and its members.
  - **Match in**: name, aliases, type and observations. Clearing a field stops the query matching it; at least one must stay on.
  - **Types**: one or more entity types.
  - **More filters**: perspective (world facts or work log), occurred after / before, as of, and whether snippets may show obsolete observations.
  - Agents' active project context never changes this page's order; the Project filter is the way to narrow it.
  - An invalid filter or date shows its message above the results.
- **Saved searches** (1.104.0): **Save this search** keeps the search on the page, its mode and filters included, under a name of its own. The saved ones are links above the results, on Home and in the [command palette](#the-command-palette). **Rename or delete** changes them. There can be 50. A saved search is the page's own address, so it always finds what is in the graph now; if its project was deleted since, the page says that the filter is invalid.
- **Results**, 20 a page with Previous / Next: name, type, the project it belongs to (or "global"), score and the fields that matched, relation count, and up to two observation snippets with the query's words highlighted (the description when no observation matches), each with its **show in graph** icon (1.100.2, see Explore). **Open in Explore** opens the entity's neighbourhood.
- **The entity panel**: click a name and its details open beside the list: aliases, description, how often agents opened it in the last 90 days (counted from 1.103.0 on; no line until they do), observations by trust, the newest first between equals (10 at a time, with **Show obsolete**), and relations both ways grouped by type. Relations open their own panel. The operator also gets **Open in Review**, which searches Review & Fix for the entity, and the same edits as in Explore (below).
- **An id** (the query is one number, with an optional leading `#`): on page 1, in any mode, that entity is shown above the results as **Entity #42** and its panel opens beside the list. The ordinary search still runs for the same text, so a number that also appears in a name or a fact (a port, a version) finds those too, and page 2 on are the ordinary pages. The type, project and perspective filters don't apply to the id. When no entity has that id, a line says **No entity #42** above the results. Guests get the same; Home's quick search does too, since it submits here.
- **Show as graph** opens Explore with exactly this page's results and the relations among them (the **From search** scope).
- The old `/search?q=…&strategy=text|vector` links still work (`vector` is Semantic).

### Explore

**Explore** (`/explore`) is the graph canvas, a toolbar above it and the entity panel beside it (the same panel as Search's).

- **Toolbar:** **Scope** (Root view: the project roots; Full graph; a project and everything under it; Neighbourhood; From search), **Layout** (force, tree, concentric, grid), **Depth** (1 or 2 hops for a neighbourhood), **Entity type** and **Relation type** filters (they only hide elements, nothing is reloaded), **Show ended relations** (1.97.0), **Fit**, and a link to Search. The scope is kept in the URL, so a reload or a shared link opens the same view.
- **Topic** (1.101.0): a topic label in use (aspects and themes, by group) and **Highlight** or **Filter**. Highlight rings every entity that carries the label, solid for its own, dashed when it inherits it from a `part_of` ancestor, dotted when only one of its facts carries it, and fades the rest; Filter keeps only those entities and the ancestors that join them to the view. The status line counts them, and the URL keeps `topic` and `topic_mode`.
- **Ended relations** (1.97.0) are history: a relation that stopped being true is kept, ended, rather than deleted. The canvas leaves them out; **Show ended relations** reloads the scope with them, drawn dashed and faded (a neighbourhood then also walks through them), and adds `ended=1` to the URL.
- **At most 2,000 entities** are drawn at a time. A bigger scope says "Showing 2,000 of N entities; pick a project to see the rest." (a neighbourhood says "at least N": it stops counting at the cap).
- **Colors** (1.104.0): orange nodes are projects, blue ones tasks, red ones issues, and grey ones everything else, in both [themes](#the-app-shell).
- **Click** a node to open its panel; **double-click** to open its neighbourhood; **hover** for a tooltip.
- **Show in graph** (1.100.2): wherever the app names a fact or an entity (Review & Fix, Find & supersede, Search, the entity panel, the audit log, the Relation vocabulary, Graph stats, an import report), a small graph icon, or the entity's name, opens Explore centred on the entity and its neighbours. A fact's link (`/explore?observation_id=41`) also opens the entity's panel at that fact, on its page, marked and scrolled into view (an obsolete or superseded fact shows the obsolete ones too); after loading, the URL keeps the entity only. An entity or fact that is gone shows as plain text, never as a link.
- **Right-click** a node for **Show in panel**, **Open neighbourhood** and **Toggle relations**. The operator also gets **Edit in panel**, **Merge into…** and **Propose deletion** (not for a project root). **Right-click** an edge for its endpoints and type; the operator also gets **Remove relation**.
- **Drag one node onto another** (operator): **Add relation…** opens the type picker (suggested types first, the direction spelled out, **Swap direction**, and optional **Valid from** / **Valid until** days: when the relation held in the world; adding a relation that was ended makes it active again, and the toast says which end it undid); **Move under…** opens a card with how many entities move and, in amber, any project change; **Merge A into B…** (same type only) opens the merge dialog. **Cancel**, or a click elsewhere, puts the node back.

![Node context menu (operator)](../images/ui/explore-context-menu.png)

![Drag-and-drop action menu](../images/ui/explore-drag-drop.png)

**Editing from the panel (operator):** **Edit** (name, type, aliases, description; a project root only **Rename** and description), **Add observation** (text and perspective), per observation **Edit** (the old text is kept as superseded) and **Retire** (marks it obsolete), per relation **End…** and **Remove**, **Merge into…**, **Propose deletion**, and **Recent changes**: the last five changes to the entity, each with **Undo** while it can still be undone.

**Topic labels** (1.101.0, [knowledge consolidation](../dream_state.md#knowledge-consolidation)): the panel lists the entity's labels, its own with who gave them (the labelling pass, an agent, or "yours") and those it inherits down `part_of` with the entity they come from, and under each fact its own labels. Everyone reads them; the operator also gets **Add a label…** on the entity and on each active fact (a label of the vocabulary, offered as you type, or a new theme of 1-3 general words, adopted at once), **×** to remove his own, and **Relabel**, which has the next labelling pass ask again for the entity and its facts (a project root: the whole project) and changes only the pass's labels. Each add or remove is a change set with an **Undo**; adding a label the pass or an agent already gave replaces their row with yours, and the Undo puts theirs back.
- **Relations (1.97.0):** the panel lists the active relations by type, each with its dates when it has them ("from 2025-06-01 · until 2026-03-31"), then **Ended relations (N)**: the latest 20 ended ones, both ways, each with when and why it ended ("ended 2026-12-01: SynthLib was replaced by SynthParser"). **End…** on an active relation asks why it ended and, optionally, until when it held: the relation stays as history, hidden from default reads (agents see it only when they ask for ended relations). **Reactivate** on an ended one makes it active again (no end, no valid until). Use **Remove** only for a relation that was never true. A `part_of` has no **End…**: an entity leaves a project by a move or a delete. Both are undoable like every panel edit.
- **Mark as source fact** (1.64.0) on an observation of an entity inside a project tags it `source-fact`: it is authoritative for that project, shows a **Source fact** badge and **Find what this outdates**, and graph_mem proposes in Review & Fix the observations of the same project it may outdate (**Unmark** removes the tag; both are undoable). An observation a fact retired or superseded shows **Outdated by:** with a link to the fact.
- An exact duplicate observation is refused. A similar one shows "Similar to: …" with **Add anyway**. Without embeddings the similarity check is skipped and the toast says "similarity not checked".
- A name already used in the same project is refused, with the message in the form.
- Project roots can be renamed but not retyped, given aliases, moved, merged or proposed for deletion.

**The merge dialog:** "Merge **A** (source, will be removed) into **B** (survivor)", **Swap direction**, a hint about which one looks canonical, and what the merge will do: the observations that move, the relations re-pointed and dropped, the aliases B gains, the `part_of` children re-parented and any entities that change project, what happens to A's own parent edge (B keeps its own parent and A's edge is dropped; or B has none, takes A's and moves with its subtree into that parent's project), and the open review rows anchored on A (a merge doesn't close them). Different types or a project root disable **Merge** and say why. If the graph changes between the dialog and **Merge**, the merge is refused ("The graph changed since the preview, review it again.") and nothing is written. A name that is already taken in a project something would move to refuses the merge too (Explore answers 422 and shows why) and nothing is written. Undo puts back both of A's edges.

![The merge dialog](../images/ui/explore-merge-dialog.png)

**Every edit is undoable.** Each one is recorded as one change set with you as the actor, shows in Home's recent activity and the panel's Recent changes, and the toast offers **Undo** for 10 minutes. After that the toast says "Undo it later from Home › Recent activity"; the change stays undoable for 30 days (7 for a merge).

**Explore never deletes.** There is no delete and no "delete duplicates" here. **Propose deletion** adds a delete suggestion to **Review & Fix** (Scan review) with an optional reason and links to it; proposing the same entity again links to the pending suggestion.

### Review & Fix

**Review & Fix** (`/review`) gathers the suggestions from dream-state compaction, project scans and the stale-memory scan, grouped (one group per entity or pair) and ranked by priority. Ranking uses impact, confidence and age; Project roots and well-connected entities weigh more.

![Needs attention](../images/ui/review-digest.png)

**Row ids (1.100.2):** every suggestion shows its id (`#939`), small and muted, so you can select it and name it: on its line in a group or a search result, in the detail pane's meta line, on the confirm cards (a group's card lists the ids it takes and those it leaves out), on the "Done" line after an action, and in **Resolved**. Type `#939` or `939` in the search box to bring that pending suggestion first, then the ones whose text matches. Each line also has a **show in graph** icon: the fact the suggestion is about (an Outdated by a fact candidate, a contradiction's first side, a move, a delete, a lifecycle repair), else its entity.

**The rail (left):**
- **Needs attention** (default): at most 10 groups at or above the attention threshold (Settings › Review policies, default 40), each a decision: **Apply high-confidence** (relationship proposals and stale memory only), **Review**, **Dismiss all**, **Snooze 30 days**. Below the cards: how many more groups sit under the threshold. With nothing above it you get **Inbox zero**, the policies' count for the week and, once a scheduled run has finished, **Last maintenance run** with when the latest finished one finished and how many of its steps were done (a newer run that is still running, or paused because you came back, doesn't hide it) ("Last maintenance run 9 Dec 15:30, 9 of 10 steps done"; 1.99.0, which replaced the next compaction time: maintenance has no fixed time any more).
- **By kind**, **By project**, **Errors**, **Scan review**: the same groups as lines; **Review** opens a group's rows.
- **Resolved**: approved, dismissed and expired suggestions with who resolved them, **Undo** while the change can be undone, otherwise **Restore** and the reason ("can't be undone: deleted for good").
- **Policies**: the latest policy runs with one **Undo** per batch. **Run policies now** and **Import suggest-merges** sit under the rail.
- The rail's counts refresh by themselves (every 30 s; every 3 s while a policy run is under way, 1.86.2). After **Run policies now** the counts, and on Policies the run list, update when the run finishes, without a reload.

**A suggestion (detail pane, right):** what it is, its edit fields (merge targets, relation type, parent), and **If applied**: the exact effects and how long it stays undoable. **Every button says what it does (1.96.1):** one line under each action of the detail card, the kind cards (Supersede…, Retire…, Keep this, Move, Keep), the confirm card and the group confirm card. **Dismiss**: nothing changes, and the suggestion isn't made again (**Restore** brings it back). **Snooze 30 days**: hidden, then back in the queue at the next policy run. **Restore**: back to pending; an applied change stays (Undo reverts it). **Apply…** only opens the confirm card, whose **Apply** writes. The list rows and the group cards stay compact and show the same text when you hover a button. **Apply…** opens a confirm card with the same effects. Merges, deletes, moves and reparents are applied one at a time; a deleted entity can't be undone, and the card says so. Deleting an entity (a `delete_entity` row) moves its `part_of` children one level up, under its own parent, with their subtrees (they become global when it had none): the card says where they go, and warns "Refused" when a name is already taken there, in which case **Apply** fails with that reason and nothing is deleted. A child parked under it by a reference stub is not moved. After **Apply**, **Dismiss**, **Snooze** or **Restore** (1.86.2) the pane shows "Done. Pick the next suggestion.", the group card shows its new count (or goes once it's empty) and the rail counts update, without a reload; **Save** keeps the suggestion open.

**Orphans (no parent):** the Parent field starts on the parent **Apply** moves to (1.86.2): the parent you saved, else the best suggested project that still exists, marked **(default)** in the list; a suggested project that was deleted shows **(gone)**. When the chosen parent or every suggestion is gone, the Dangling policy dismisses the suggestion.

**Libraries (relation retype: swap and add, Dream State R1b):** dream state proposes to turn a framework, gem, tool, software library or test framework (the types listed in Settings › Review policies › Dependency-like entity types) that is `part_of` a project into the project's `depends_on` it. The card says **Swap**, shows both ends ("'SynthLib' part_of 'SynthApp' becomes 'SynthApp' depends_on 'SynthLib'"), what it does to scope ("SynthLib and its 2 children leave SynthApp's scope (they become global)") and the evidence: the entity's type and up to three facts of the project that say it uses it. **Apply…** swaps the edge and moves the library, with its own children, out of the project's scope; Undo brings it back. When a global entity already has the library's name, Apply is refused and a merge suggestion for the two appears (merge them, then apply the swap again); when one of its children's names is taken globally, Apply is refused naming the child. An **Add** card is an orphan library: Apply creates the project's `depends_on` it and changes no scope. Both are applied one at a time; the "Auto-apply dependency swaps" policy (off by default) can apply swaps for you.

**Relation review (removal fact, Dream State R1c):** a fact of a project says that something the project still depends on, or a library it still holds as a direct part, was removed, replaced or dropped ("SynthApp replaced SynthLib with SynthParser"). The card shows the relation ("Relation #41: 'SynthApp' depends_on 'SynthLib'") and the fact, both read live. Since 1.97.0 it offers **End the relation…**: its confirm card says what ends (the fact as the reason, the fact's `valid_from` as the relation's valid until), the relation that replaced it when the fact names one the project depends on, and, for a library's `part_of`, the swap that comes first ("SynthLib leaves SynthApp's scope (it becomes global)"). **End the relation** ends it, one row at a time, undoable for 30 days. **Dismiss** it when the relation still holds, for instance when the fact names the entity as the replacement ("migrated away from OldLib to SynthLib"): it won't come back for that fact. If the relation was never true, remove it by hand (Explore). The row goes by itself when the relation is ended or gone, or the fact is gone. The "Auto-end removed dependencies" policy (off by default) can end the clear cases for you.
- **Ended relations on the cards:** a `relation_review`, `relation_retype` or `delete_relation` card adds "(ended)" after a relation that is ended.

**Show in graph on the cards (1.100.2):** each fact card (both sides of a contradiction, the source fact and the candidate of Outdated by a fact, a lifecycle repair's observation, a relation review's removal fact, the scan review kinds' facts and entities, a stale-memory row's entity and facts) has the **show in graph** icon (see Explore).

**Contradictions:** the two observations side by side; **Keep this** on either side opens the confirm card (the other side is marked obsolete, undoable for 30 days). **Both are right** dismisses the pair for good.

![A contradiction in the detail pane](../images/ui/review-contradiction.png)

**Outdated by a fact (1.64.0):** when a source fact is added or changed, the observations of the same project it may outdate show up under **By kind › Outdated by a fact**: the fact and the observation side by side, the judge's verdict and reason (or `unjudged` when the local LLM isn't available), and a guard badge when the text names a version, an environment or a work log. When the guard says `context`, a hint under it (1.96.1), repeated above the confirm card's replacement text, says what that means (in front of the card's suggested replacement, a short note says it was written across the guard): the observation names a version or an environment the source fact doesn't, or it is a work-log entry, so old isn't wrong; Dismiss unless the source fact really replaces it (on a row from the contradiction fallback, the other side is the newer observation). **Supersede…** opens the confirm card with the replacement text (the judge's suggestion, else the fact's text) to edit; **Retire…** marks it obsolete. Both record the fact ("Outdated by") and can be undone. **Dismiss** says the fact doesn't outdate it, for this pair only. Statements that name another project are never proposed, and neither are two facts on one entity that name no entity and share no LLM word (1.96.1): the policy dismisses such a row, judged or not ("the facts' LLM words share nothing"). With knowledge consolidation on, it also dismisses a row whose observation has since been called a work log ("a work log is never outdated or contradicted").

**Find & supersede** (`/review/supersede`, linked from the rail and from a source fact's panel row): search observation text in one project (or all projects, view only), optionally with a source fact to add its similar observations and their guard and verdict. Tick rows (at most 200, one project), then **Supersede with** one text (or the fact's text) or **Retire**, with an optional reason: one undoable change, with Undo in the toast for 10 minutes and later in System › Activity. Rows that changed since the page loaded are skipped and counted. Inactive rows can be shown but not selected. Each row's entity name and the icon after its text open it in Explore (1.100.2).

![Group preview](../images/ui/review-group-preview.png)

**Group actions** always show a confirm card listing exactly which suggestions are included and which aren't (and why). Group apply takes only relationship proposals and stale-memory rows that aren't snoozed, at most 100, and refuses if the group changed since the card was shown. **Dismiss** suppresses a suggestion for good; **Snooze** hides it for 30 days.

**Undo:** after each action the toast offers **Undo** (it doesn't time out), or says why the change can't be undone. Undo is also in **Resolved** and **Policies**, for 30 days (7 for merges).

**Keyboard:** `j`/`k` next/previous, `Enter` open, `a` apply, `d` dismiss, `s` snooze, `e` save edits, `r` restore, `x` select, `/` search, `1`/`2` keep the first/second side of a contradiction (opens the confirm card), `?` the [keyboard help](#keyboard-shortcuts). Shortcuts don't fire while you type in a field, and `Enter` on a focused button or link presses it.

**Auto-end removed dependencies (1.97.0, off by default):** ends a project's `depends_on` from its relation review row, as **End the relation** would, only when all four rules agree; any doubt leaves the row for you. 1. The fact names the entity as what was removed ("removed SynthLib", "dropped the SynthLib gem", "replaced SynthLib with SynthParser"; not "migrated away from OldLib to SynthLib", "SynthLib was removed" or "removed SynthLib's wrapper"). 2. It doesn't also name the entity as the replacement, right after "replaced … with/by", "switched to", "migrated to", "moved to", "upgraded to" or "in favour of". 3. No newer fact of the project says the entity is used. 4. Nobody made the relation active again in the last 90 days (an Undo, **Reactivate**, or an agent adding it again), so a revert sticks. A library's `part_of` row is never taken (its swap moves scope). **Undo** on the run (Review › Policies) makes its relations active again, and their rows stay for you.

**Settings › Review policies:** the policies, run with the scheduled jobs (dismiss dangling suggestions, dismiss stale memory no longer flagged, expire old low-confidence ones; auto-apply high-confidence relationships, expired validity, source fact supersedes, dependency swaps and removed dependencies, all off by default; the source fact one only ever applies facts an operator marked, the swap one never a swap whose project says it owns the library), the attention threshold, the backlog ceiling and the dependency-like entity types. Out-of-range values are refused; every change is in the audit log.

**Pruning:** approved, dismissed, expired and ignored rows are deleted every day once they're older than the retention set in **Settings › Telemetry** (`compaction_review_row_retention_days`, 30 days by default); a snoozed row is kept until its snooze ends.

### Undo (1.57.0)

Every graph write, merge (including compaction auto-merges), review action and Explore edit is recorded as a change set. The operator can undo one within 7 days for merges, 30 days for everything else: from the toast (Explore's toasts offer it for 10 minutes), from **Review › Resolved** or **Policies**, from an entity panel's **Recent changes**, or with `POST /changes/:uuid/undo`. **A deleted entity comes back too (1.103.0)**, with its facts, relations, children, labels and "fixed by" links; if its name was taken since, a child was moved, or the other end of a relation is gone, nothing changes and the message says which. A deleted project comes back with Cloud off. Sets from before 1.103.0 that deleted an entity, and sets that mix a merge with other writes, can't be undone. Guests can't undo (403).

### Projects & Data (1.62.0)

Operator only; a guest gets 403 from every page.
- **Projects** (`/projects`): one row per Project root with its last scan (kind, status, age), its last import and its pending scan-review groups (a link into Review › Scan review for that project), plus **Open in Explore**. With no projects yet it links to **New scan** and **Import**.
- **Scans** (`/projects/scans`): every scan, newest first. **New scan** is one form for both kinds:
  - the project folder, checked as you type: the line under the field is what `ScanRootPolicy` would do with the path (the same check as **Settings › Project scans**). The scannable folders are chips; click one to fill the field;
  - project name, aliases, mode, file globs and **Dry run**;
  - **Guided (step by step)** swaps mode and globs for the steps of a guided scan.

  A path the policy refuses comes back on the form with its message, and nothing is queued. A scan's page (`/projects/scans/<id>`) follows its progress live and shows its counters (including files skipped outside the root or as denylisted), the fallback reason, any error, **Continue** / **Stop** and the steps for a guided scan, and its project's scan-review groups.
- **Imports** (`/projects/imports`): upload a graph_mem-sql script (`.sql`, up to 50 MB; any other file is handed to the validator, which refuses what is not a script and says why). The page takes scripts only: a JSON file (its name ends in `.json`, or it starts with `{` or `[`) is refused on the form, with nothing stored or written, and the message points to the SQL export (Projects › Exports, or `bin/rails graph_mem:export_sql`) and, for a Graphify `graph.json`, to `bin/rails graphify:import` (the JSON import and its review page were retired in 1.94.0; see [data_exchange.md](../data_exchange.md#what-it-is-and-when-to-use-it)). The upload is validated and run as a dry run, and nothing is written. A file that must not run is refused on the upload form with the reason ("This file was refused before anything ran: …"), and so is a guard's refusal ("The import was refused and nothing was written: …"); a busy membership lock says to try again in a minute ([troubleshooting](../troubleshooting.md#problem-an-sql-import-was-refused)). A fact the script adds to an existing entity is compared with the entity's facts by meaning after the commit (see `import_observation_duplicate_max_distance`, [settings](../app_settings_reference.md#imports)), and a likely duplicate becomes a review row.
  - **Preview:** where the script comes from (graph_mem version, export time, roots), a backup reminder (an SQL import has no one-click undo; **System › Backups**), the counts per table (new, claimed, updated, unchanged, kept local, skipped; for topic labels and "fixed by" links, when the script carries some, also replaced and the reasons for the skipped ones), the entities matched by alias or claimed from a global namesake, the skipped links and the dropped `outdated_by` links with their reasons, and every affected row, filterable by table and action. **Run full maintenance now** (off by default) starts "Run all scheduled jobs now" once the follow-up ends; **Execute import** validates the stored file again and runs it for real; **Cancel import** drops the upload.
  - **Report:** the same counts and notes, the affected rows (entities link to Explore), and an **After the import** card for the follow-up job: embeddings, trust scores, keyword paths, review rows seeded, whether compaction started, and a warning when the near-duplicate check could not compare some new facts. The card has **Run full maintenance now** until it has been asked for.
  - **History:** every import is listed, the command-line ones included, and any past report can be opened again (imports made before 1.94.0 stay and open their report). SQL imports list with their counts ("N new, N updated, N kept local"). One run by `graph_mem:import_sql` appears with its file name; a script run by hand with the `mariadb` client appears too, labelled "graph_mem-sql script run outside the app", and its report says no follow-up ran (the scheduled jobs, or **Run full maintenance now**, do the rest). The recipe, merge rules, guards and the follow-up are in [data_exchange.md](../data_exchange.md).
- **Exports** (`/projects/exports`): tick roots (Projects first, then every entity without a parent, a library a project depends on included; up to 500 listed, filter by name for the rest) and **Export selected**. A Project's export also carries the libraries it depends on, with their children (1.96.0). Every export is a graph_mem-sql script (1.94.0; the JSON export was retired): a file that syncs the roots to another machine, keeping retired facts and their links, and (1.101.1) topic labels and "fixed by" links, with a hint on the form saying so. The export runs in the background; its page shows progress (one step per staging table) and then **Download**. A script is named after its first root (`synthprj.sql`, or `synthprj_plus_2.sql` for three roots). Files are deleted after an hour, and an expired download says so (HTTP 410). An export made before 1.94.0 shows as **JSON (retired)** in the history, with no download link; its download answers 410. `GET /data_exchange/export` returns the script directly for scripts (`format=json` answers 400). The recipe from one machine to another and the merge rules are in [data_exchange.md](../data_exchange.md).

### System

- **Embeddings**: see the [operator embeddings guide](../operator/embeddings.md).
- **Telemetry**: see [operator tool telemetry](../operator/telemetry.md).
- **Audit log**: browse changes by action, record type, actor, record id and time window. **Tool** and **Request** (1.97.0) say which MCP tool wrote the row and the request it came with (cut to its first characters; hover for the whole id); the request id links to the rows of the same change set, one call's writes. The tool is empty for a write from the operator UI or REST; jobs, dream state and the SQL import record neither. **Actor** is what the server knows (`mcp:<tool>`, `operator:…`, `api:…`); the "claimed: …" line under an MCP actor is what the client and its agent say about themselves (client id, client software, the `source` prefix), not verified. **Reason** comes from a delete, a supersede or retire, or the task part of the source. An entity's record links to Explore, and a fact's has the **show in graph** icon after its text (1.100.2); a gone one is plain text.
- **Health** (`/system/health`): one row per check, its status in words and a link to the page that fixes it: database, embedding service (with the probe's time), vector search, summaries, job queue (waiting and failed), last backup, backup folder (writable or not), scan mounts (each root, read-only or not), MCP access, guest access, version and pending migrations. **Raw snapshots** (collapsed) holds the diagnostics the old dashboard showed. `/system/health.json` returns the same checks as `{ version, status, generated_at, checks: [{ key, status, value }] }`, words only (no path, URL or host name), and needs the operator like the page; uptime monitors use `/up`.
- **Access** (`/system/access`): whether the operator's credentials are configured (production refuses the default password), the guest's state (not configured, clashes with the operator, turned off, available), whether `/mcp` needs a bearer token, and the session lifetimes. Below: the guest toggle and the MCP allowlists ([MCP access control](../mcp_access_control.md)). Nothing on the page shows a password or token.
- **Activity** (`/system/activity`): every change set, newest first, 50 a page, with who (and, for MCP, the claim) and when, the MCP **Tool** and the **Request** id (1.97.0; the id links to the change set's rows in the Audit log), and **Undo** while it can still be undone. The row-level history is the **Audit log**. Filter it by **Kind**, **Who** and **Tool** (the selects list what the table holds, up to 50 each; **Who** takes the actor's family, so `mcp` matches `mcp:...`, and an exact actor such as `compaction:12` from a link matches that one only). A line says "N of M change sets", the page links keep the filters, and **Reset** clears them.
- **Settings** (`/system/settings`): every runtime setting is described in the [app settings reference](../app_settings_reference.md). Each tab has its own **Save** button and saves only its own fields; a value out of range comes back marked (HTTP 422) and nothing in the tab is saved.
- **Backups** (`/system/backups`): the backup settings, **Run backup now**, and the backup files. **Restore** opens a card that asks you to type the file name; the button stays disabled until it matches, and the server checks it again.
- **Background jobs** (`/system/jobs`): the compactor, garbage collector and relation-repair cards, the Relation vocabulary card (Relation types before Dream State R3-2), and the graph totals, whose line links to **Graph stats**. The compactor card's phase stepper has five phases since Dream State R1b (`dependency_edges` second), and its **Dependency rows queued** chip counts the swap and add suggestions of the run; **Relation reviews queued** counts the removal-fact suggestions (R1c), which the same phase queues after its swaps.
  - **Relation vocabulary** (1.93.0 as Relation types; R3-2): the card counts the verbs to confirm and the suspended ones, then shows the last sweep (when, by whom, scanned, retyped, case only, merged, queued, errors), a bar while one runs, and how many stored relation types are neither canonical nor mapped. **Canonicalize relation types** opens a dry run: counts only, nothing written. **Run the sweep now** on that page queues it; it is refused while a sweep is queued or running, and while a dream-state run is running (the compactor's first phase is the same sweep). A sweep retypes a variant to its canonical type, merges it into an identical edge that already has that type, and never writes a `part_of` edge: it queues a review row for that instead (Review & Fix, kind `relation_retype`, applied one at a time). Ended relations are canonicalized too; an ended one that would become `part_of` is skipped (**Skipped (ended)**), and a merge keeps the surviving edge active when either was (1.97.0). When the row's entity already has a parent, its card offers **Move under** the row's target or **Keep** the current parent (the variant then becomes `relates_to`), each through the usual confirm card. **View the changes** opens the run's report, a list to reverse a change by hand: the sweep's change sets can't be undone, and Activity says so in their Undo column.
  - **Run all scheduled jobs now** (1.81.0): one switch runs every maintenance job once, in a safe order. Since 1.99.0 production starts it by itself when the machine is idle ([the idle trigger](../dream_state.md#when-it-runs-the-idle-trigger-r3-3b)): after an hour with no MCP tool call, no page of this app and no REST request (the live refreshes don't count), once per idle period and at least 6 hours after the last start. The card then says "Started automatically: nothing used graph_mem for a while. It stops when someone comes back." When you come back, the run stops between steps and the card says "Paused because someone came back: it resumes by itself after the next idle period." A run you stop stays stopped (and no new one starts) until you resume or start over; a run you resume runs to its end. Its settings are on **Settings › Feature Flags**: **Start the scheduled jobs when the machine is idle** (on), **Idle minutes before the scheduled jobs start** (60) and **Minimum hours between two starts** (6); while no run has finished for 24 hours, 15 idle minutes are enough.
  - **Repair relation duplicates**: deletes the extra `part_of` parents and the newer edge of each reverse pair (a failed run can come from them). Since 1.93.1 it takes the membership lock and moves each child into the project of the parent it keeps. If a child's name is already taken there, the notice says "Relation repair refused, nothing was deleted: …" and nothing changes: rename or re-parent one of the two, then run it again. The nightly integrity check never deletes a `part_of` edge; it queues review rows. See [dream_state.md](../dream_state.md).
  - **Relation vocabulary** (`/system/jobs/relation_types`, from the card's second button, **Relation vocabulary (N unmapped)**): first the **Verbs** dream state counts in the facts ("Added SynthService" on a Step is `add`, knowledge → code). A **candidate** shows its counts (uses, holders, pairs, its share of the verb's uses), the type pairs, three example facts and the suggested relation: **Confirm** takes the suggestion, **Change…** picks another type or direction (the types whose gloss is nearest come first; never `part_of` or `relates_to`, which no verb maps to) or creates a new type with a one-sentence gloss, **Ignore** keeps counting it but never applies it. **Confirmed** verbs (the 48 seed rows among them, written by the first dream-state run: until then the section says so) have **Suspend** and **Change…**, **suspended** ones **Resume** and **Change…**. Since 1.100.2 a confirmed or suspended verb that isn't a seed verb also has **Ignore**, to take it back: dream state keeps counting it and writes no more edges for it, and its mapping is cleared; the edges it already wrote stay (remove a wrong one in Explore or under the last pass), and a learned type created for it stays in **Mappings** (once no verb maps to it, it can be removed there). The confirm says so. A seed verb keeps **Suspend** only. The verbs still below the bar are listed folded, read-only; the ignored ones are listed folded with **Change…**, which maps such a verb again and confirms it, its counts restarting (as after **Resume**). **Change…** reads each direction by role (1.100.2), "the fact's entity → the entity it names" and "the entity it names → the fact's entity", so the two choices differ even when both ends have the same class (knowledge → knowledge); the verb's type pair when it has only one ("Step → Service"), else its shape, follows as a hint, and one of its example facts under **Direction** names the fact's entity and the entity it names. After a new type, the page lists the unmapped stored types spelled near it, each with **Map here**. Nothing here writes an edge. A suspended verb says why ("Suspended: 6 of 30 of its edges removed"), and Home's Relation vocabulary line lists the same reasons. With **Write relation links** on (System › Settings, R3-3a), dream state writes the edges of the confirmed verbs, and the page's **Last pass that wrote links (<time>)** section lists those of that pass still there (a run that writes nothing leaves the older pass in place, hence the time): its summary ("3 relation links: add 2, fix 1") with a link to its **Undo** on Activity, then each edge with its verb, its two entities, the fact it came from and **Remove**. Remove (like Explore's) deletes the edge for good: dream state never writes that pair again, and counts it against the verb, which is suspended once too many of its edges are removed. Ending an edge instead counts nothing. The compactor card shows the same summary as "Last links written <time>: …". On Review & Fix, a relation link exception row's **Relation type** list offers each reading as the edge it writes; picking one writes that edge, its direction included, even when two readings share a type. A learned type's row in **Mappings** can't be removed while a verb maps to it.
  - Below the verbs, the **unmapped relation types**: each stored type that is neither canonical nor mapped, with its count, the spellings it is stored under and two example edges. Filter the list, **Map** a type to a known type (a learned one too), or **Accept** it as a known type of its own. The **Mappings** table lists every mapping row, a learned type with its gloss, each with **Remove**. None of these changes a relation: the next sweep applies a mapping, and removing a row leaves relations as they are. See [dream_state.md](../dream_state.md#relation-vocabulary-card).
  - **Topic vocabulary** (1.101.0, the card after the Relation vocabulary): the labels by group and status (aspects, a closed list; themes adopted, counting, variants, ignored), when they were last counted, and **Topic vocabulary** to open the page (`/system/jobs/topic_labels`). The page lists the **aspects** with their counts (fixed in code, so they take an alias and nothing else), then the **themes**: adopted, counting, and folded, the variants and aliases (with the label each reads as) and the ignored ones, each with its uses, holders and projects and who gave it. A label's other names are under it ("Also: docs"). A theme is adopted by the labelling pass's count once 10 uses, 3 holders and 2 projects carry it; a near spelling is folded into an adopted one as a variant. Per theme: **Rename…** (every fact and entity reads the new form at once; the old form stays as a variant, so an agent or the pass naming it lands on the renamed label; a form another label already has is refused, with a **Merge** offer into that label; renaming back swaps the two), **Merge into…** (another theme or an aspect, typed with suggestions; never one of its own variants), **Add alias…** (since 1.102.0, on aspects too: another name for the label, read as it everywhere; 46 come built in, such as "docs" for documentation; a name another theme has is refused, with a **Merge** offer of that theme into this label; an aspect's name and another label's alias are refused; the labelling pass finds some too, each marked "An alias the consolidation pass found"; **Restore** on the alias takes it back for good), **Ignore** (the label reads, lists and prompts nothing; its assignments stay) and **Restore** (an ignored label or a variant back as a label of its own, which no count folds again). Nothing here writes a change set or touches a label already given. The compactor card also shows the newest labelling pass's digest ("Last topic labels pass <time>: …"), with a link to its Undo on Activity.
- **Graph stats** (`/system/stats`, 1.100.0): what the graph holds, in nine sections, every entity name a link to Explore. **Totals** are chips (entities, facts, relations, ended relations, audit rows, orphans, god nodes). **Fact status** counts the facts per status, zeros included. **Per project** has a row per project root plus **Global** (entities of no project that aren't roots): its entities (the root counts in its own project), its active facts, and its active relations, that is the active relations with at least one end in the project. A relation between two projects counts in both, so that column doesn't add up to the total of active relations. **Entity types** and **Relation types** (active and ended) count the rows per type. **Most connected** lists the ten entities with the most relations (ended ones included, as the tool counts them), **God nodes** the first ten with more than 100 (an empty state says when there are none), and **Recently updated** the ten changed last. **Latest maintenance reports** shows the newest report of each type with its count and a link to **Background jobs**, where the reports are. The page, the `get_graph_stats` tool and `GET /api/v1/maintenance/stats` read the same numbers; the tool and the endpoint answer what they always answered.
- **Typed confirmations**: besides restore, **Regenerate all** and **Drop indexes** on Embeddings ask you to type `REGENERATE` / `DROP`, and pruning the audit log asks for the number of rows it will delete.
- **Queue** (`/system/queue`): Mission Control shows queues, failed jobs (retry or discard), workers and recurring tasks. It opens as a full page with its own navigation; **Back to main app** returns to the shell.
- **API docs**: Swagger UI for the REST API, with its own page.

## The read-only guest

The guest account lets someone else browse the graph without being able to change anything.

### Turning it on

1. **Set a guest password**, either as `GRAPH_MEM_GUEST_PASSWORD` or as Rails credentials `guest.password`.
   - The username defaults to `guest`; override it with `GRAPH_MEM_GUEST_USERNAME` or `guest.username`.
   - ENV wins over credentials, and a blank ENV value counts as unset.
2. **Restart the app.** The guest credentials are read once per process.
3. **Check the boot log line:**
   - `[guest access] configured` means it's on.
   - `[guest access] not configured (no guest password)` means no password was found.
   - `[guest access] disabled: guest username or password equals the operator's` means the guest clashes with the operator. The guest's username and password must both differ from the operator's.

**System › Access › Guest access (read-only)** switches the guest on and off without a restart. It's on by default, but it has no effect until a password is set.

### What a guest sees

The guest gets **Search** and **Explore**, a **Read-only guest** badge, and **Sign out**. After sign-in a guest always lands on Search. On Search the guest gets the same results, panels and **Show as graph** as the operator, without **Open in Review**. The saved searches are there as links, and only the operator can save, rename or delete one. The [command palette](#the-command-palette) offers a guest these two pages, the saved searches and entities.

![Guest shell](../images/ui/guest-search.png)

In **Explore**, the guest gets the same canvas, toolbar and panel: browse, pick a scope, open neighbourhoods, toggle relations and read the panel. There are no edit items in the menus, no edit forms in the panel, no Recent changes, and dragging a node only moves it on the screen. Every Explore write answers a guest with 403.

![Explore as guest: read-only node menu](../images/ui/guest-explore.png)

Every other page answers with **Operator only** (HTTP 403), including Review, Projects & Data and every System page (Health and its JSON, Settings, Backups, Access, Activity, Graph stats, Queue, the Audit log). Home sends a guest to Search, and API docs answers 404.

![The 403 page a guest sees](../images/ui/guest-forbidden.png)

**Guest limits:**
- **Search rate:** up to 60 searches a minute per IP, page, command palette and API combined, and 300 a minute across all guests. After that, a "Too many searches" page or a `429` with `Retry-After`. The 300 is shared: one busy guest can use it up for every guest until the minute passes. Opening a result's panel or "Show as graph" doesn't count.
- **API:** only the read endpoints that Search and Explore use. Every other `/api/v1` endpoint returns `403`. The list is in [mcp_access_control.md](../mcp_access_control.md#http-api-apiv1).
- **No MCP:** `/mcp*` ignores browser sessions, so a guest cookie never grants MCP access.
- **No project scoping:** a guest can read all graph content.

### Turning it off

Turn **Guest access** off in Settings, or change or remove the guest password and restart. Either way, signed-in guests are sent to the sign-in page on their next click, with "Guest access is disabled."

![A guest signed out after Guest access was turned off](../images/ui/guest-access-disabled.png)

## Security notes

- **Content Security Policy:** it's enforced.
  - Scripts must carry the per-request nonce, and there are no inline scripts or inline event handlers.
  - Violations are reported to `/csp-reports` and logged as `[CSP] violation report`.
  - Swagger UI at `/api-docs` keeps rswag's own policy.
- **Guest enforcement is server-side.** Hiding buttons is only cosmetic.
  - Every controller action is operator-only unless it explicitly allows guests.
  - The route-matrix spec (`spec/requests/role_matrix_spec.rb`) walks every route to keep it that way.
- **MCP and the REST API** have their own access control (network allowlist and bearer token). See [mcp_access_control.md](../mcp_access_control.md).

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| "Too many sign-in attempts" | 10 attempts in 3 minutes from your IP. Wait a few minutes. |
| Production shows "Configuration required" (503) | The operator password is still `changeme`. Set `OPERATOR_PASSWORD` (or credentials `operator.password`) and restart. |
| `guest` + password says "Invalid username or password" | No guest password is configured, the guest clashes with the operator, or Guest access is off. Check the `[guest access]` boot log line and the Settings toggle. |
| A guest is signed out with "Guest access is disabled." | The toggle was turned off, or the guest password changed. |
| A guest sees "Too many searches" | More than 60 searches a minute from that IP, or 300 across all guests (one shared budget, so another guest's searches count too). Wait a minute. |
| A guest sees "Operator only" | Expected for every page except Search and Explore. |
| Something on a page doesn't work and the browser console shows "Refused to …" | A Content Security Policy violation. Look for `[CSP] violation report` in the Rails log and report it: new pages must not use inline scripts or `on…=` attributes. |
| The Review badge seems out of date | It's cached for 30 seconds. |
