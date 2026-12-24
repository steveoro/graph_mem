Rails.application.routes.draw do
  # /api-docs (Rswag) is restricted to authenticated operators.
  constraints(OperatorSessionConstraint.new) do
    mount Rswag::Api::Engine => "/api-docs"
    mount Rswag::Ui::Engine => "/api-docs"
  end

  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Serve WebSocket cable requests for real-time progress updates
  mount ActionCable.server => "/cable"

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # CSP violation reports (CSP enforced since 1.56.0)
  post "csp-reports", to: "csp_reports#create"

  # API routes
  namespace :api do
    namespace :v1 do
      # Search route defined first to ensure it takes precedence
      get "memory_entities/search", to: "memory_entities#search"

      resources :memory_entities do
        post "merge_into/:target_id", to: "memory_entities#merge", on: :member
        resources :memory_observations, only: [ :index, :create, :destroy, :show, :update ] do
          get "rank", to: "memory_observations#rank", on: :collection
          post "detect_contradictions", to: "memory_observations#detect_contradictions", on: :collection
          delete "delete_duplicates", to: "memory_observations#delete_duplicates", on: :collection
        end
      end

      resources :memory_relations, only: [ :index, :create, :destroy, :show, :update ]

      # Context management
      get "/context", to: "context#show"
      post "/context", to: "context#create"
      delete "/context", to: "context#destroy"

      # Subgraph search
      get "/search/subgraph", to: "search#subgraph"
      post "/search/subgraph_by_ids", to: "search#subgraph_by_ids"

      # Bulk operations
      post "/bulk", to: "bulk#create"

      # Maintenance and stats
      get "/maintenance/suggest_merges", to: "maintenance#suggest_merges"
      get "/maintenance/stats", to: "maintenance#stats"

      # Status and utilities
      get "/status", to: "status#index"
      get "/time", to: "status#time"

      # Graph data endpoint
      get "graph_data", to: "graph_data#index"

      get "/graph/traverse", to: "graph_traversal#traverse"
      get "/graph/shortest_path", to: "graph_traversal#shortest_path"

      post "summarize", to: "summaries#create"

      # Project source scan
      post "scan", to: "scan_projects#create"
      get "scan/:id", to: "scan_projects#show", as: :scan_project
    end
  end

  # Data Exchange routes for import/export and cleanup
  resources :data_exchange, only: [] do
    collection do
      # Export (sync, a direct download) and the root list (JSON)
      get :export
      get :root_nodes

      # Entity autocomplete for the Review page's edit fields
      get :entity_search

      # Cleanup routes
      get :orphan_nodes
      post :move_node
      post :merge_node
      delete :delete_node

      # Relation management routes
      get :duplicate_relations
      delete :delete_duplicate_relations
      post :create_relation
      patch :update_relation
      delete :delete_relation
    end
  end

  get "search", to: "search#results"
  resources :saved_searches, only: [ :index, :create, :update, :destroy ]
  # UI-3: the read-only entity panel (Search's side frame; operators and guests).
  get "entities/:id/panel", to: "entities#panel", as: :entity_panel
  # UI-4b: Explore (operators and guests).
  get "explore", to: "explore#show", as: :explore
  # Explore's edits (operator only): HTML/Turbo forms, each in an explore.* change set.
  namespace :explore do
    resources :entities, only: [ :update ] do
      post :propose_deletion, on: :member
      # R4-1b: the panel's topic labels, and Relabel.
      post :relabel, on: :member, to: "topic_labels#relabel"
      resources :observations, only: [ :create ]
      resources :topic_labels, only: [ :create, :destroy ]
    end
    resources :observations, only: [ :update ] do
      post :retire, on: :member
      post :fact, on: :member
      resources :topic_labels, only: [ :create, :destroy ]
    end
    resources :relations, only: [ :new, :create, :destroy ] do
      post :end_relation, on: :member
      post :reactivate, on: :member
    end
    resources :moves, only: [ :new, :create ]
    resources :merges, only: [ :new, :create ]
  end
  # UI-6: Projects & Data (operator only).
  get "projects", to: "projects#index", as: :projects
  namespace :projects do
    resources :scans, only: [ :index, :new, :create, :show ], param: :operation_id do
      get :check_path, on: :collection
    end
    resources :scan_skills, only: [ :update ], param: :operation_id
    resources :cloud_access, only: [ :update ]
    # :id is the upload's import session for show (an SQL script's preview), execute and destroy
    # (cancel), and the executed import's operation id for report and maintenance.
    resources :imports, only: [ :index, :new, :create, :show, :destroy ] do
      member do
        post :execute
        get :report
        post :maintenance
      end
    end
    resources :exports, only: [ :index, :create, :show ], param: :operation_id do
      get :download, on: :member
    end
  end
  # UI-5b: Review & Fix (operator only).
  get "review", to: "review#index", as: :review
  # Fact supersede F5: Find & supersede (operator only).
  get "review/supersede", to: "review/supersede#index", as: :review_supersede
  post "review/supersede", to: "review/supersede#create"
  scope "review", controller: "review", as: "review" do
    get "group", action: :group, as: :group
    get "group/preview", action: :group_preview, as: :group_preview
    post "group/apply", action: :group_apply, as: :group_apply
    post "group/dismiss", action: :group_dismiss, as: :group_dismiss
    post "group/snooze", action: :group_snooze, as: :group_snooze
    post "policies/run", action: :run_policies, as: :run_policies
    get "live", action: :live, as: :live
    post "import_suggest_merges", action: :import_suggest_merges, as: :import_suggest_merges
    get "rows/:uuid", action: :show, as: :row
    patch "rows/:uuid", action: :update
    get "rows/:uuid/preview", action: :preview, as: :row_preview
    post "rows/:uuid/apply", action: :apply, as: :row_apply
    post "rows/:uuid/dismiss", action: :dismiss, as: :row_dismiss
    post "rows/:uuid/snooze", action: :snooze, as: :row_snooze
    post "rows/:uuid/restore", action: :restore, as: :row_restore
  end
  # UI-4a: operator-only undo of a recorded change set.
  resources :changes, only: [], param: :uuid do
    post :undo, on: :member
  end

  namespace :operator do
    get "login", to: "sessions#new", as: :login
    post "login", to: "sessions#create", as: :session
    delete "logout", to: "sessions#destroy", as: :logout
  end

  # UI-7: System (operator only; System::BaseController).
  get "system", to: redirect("/system/health", status: 301), as: :system
  namespace :system do
    get "health", to: "health#show", as: :health
    get "settings", to: "settings#show", as: :settings
    patch "settings", to: "settings#update"
    delete "settings/legacy_scan_roots", to: "settings#clear_legacy_scan_roots", as: :clear_legacy_scan_roots
    post "settings/bridge_probe", to: "settings#bridge_probe", as: :bridge_probe

    get "backups", to: "backups#index", as: :backups
    post "backups", to: "backups#create"
    delete "backups", to: "backups#destroy"
    patch "backups/settings", to: "backups#update_settings", as: :backup_settings
    post "backups/restore", to: "backups#restore", as: :restore_backup

    get "access", to: "access#show", as: :access
    patch "access", to: "access#update"

    get "activity", to: "activity#index", as: :activity

    get "embeddings", to: "embeddings#index", as: :embeddings
    post "embeddings/test_connection", to: "embeddings#test_connection", as: :test_embeddings_connection
    post "embeddings/backfill", to: "embeddings#backfill", as: :backfill_embeddings
    post "embeddings/regenerate", to: "embeddings#regenerate", as: :regenerate_embeddings
    post "embeddings/add_indexes", to: "embeddings#add_indexes", as: :add_embeddings_indexes
    post "embeddings/drop_indexes", to: "embeddings#drop_indexes", as: :drop_embeddings_indexes

    get "telemetry", to: "telemetry#index", as: :telemetry
    post "telemetry/prune", to: "telemetry#prune", as: :prune_telemetry

    get "audit_log", to: "audit_log#index", as: :audit_log
    post "audit_log/prune", to: "audit_log#prune", as: :prune_audit_log

    get "jobs", to: "jobs#index", as: :jobs
    get "jobs/cards", to: "jobs#cards", as: :jobs_cards
    get "stats", to: "stats#show", as: :stats
    post "jobs/compaction/start", to: "jobs#start_compaction", as: :start_compaction
    post "jobs/compaction/pause", to: "jobs#pause_compaction", as: :pause_compaction
    post "jobs/garbage_collection/run", to: "jobs#run_garbage_collection", as: :run_garbage_collection
    post "jobs/relations/repair", to: "jobs#repair_relations", as: :repair_relations
    post "jobs/scheduled_run", to: "jobs#scheduled_run", as: :scheduled_run
    # R1a: relation types (the sweep's dry run and start, its reports, the unmapped types).
    get "jobs/relation_types", to: "relation_types#index", as: :relation_types
    get "jobs/relation_types/sweep", to: "relation_types#preview", as: :relation_types_sweep
    post "jobs/relation_types/sweep", to: "relation_types#sweep"
    get "jobs/relation_types/reports/:id", to: "relation_types#report", as: :relation_types_report
    post "jobs/relation_types/map", to: "relation_types#map", as: :map_relation_type
    post "jobs/relation_types/accept", to: "relation_types#accept", as: :accept_relation_type
    delete "jobs/relation_types/mappings/:id", to: "relation_types#destroy_mapping", as: :relation_type_mapping
    # R3-2: the verbs of the Relation vocabulary page (Confirm, Change…, Ignore, Suspend, Resume).
    get "jobs/relation_types/verbs/:id/edit", to: "relation_verbs#edit", as: :edit_relation_verb
    patch "jobs/relation_types/verbs/:id", to: "relation_verbs#update", as: :relation_verb
    %w[confirm ignore suspend resume].each do |action|
      post "jobs/relation_types/verbs/:id/#{action}", to: "relation_verbs##{action}", as: :"#{action}_relation_verb"
    end
    # R3-3a: Remove on the list of the last pass's edges (a revert, like Explore's Remove).
    delete "jobs/relation_types/links/:id", to: "relation_verbs#remove_link", as: :relation_link
    # R4-1b: the Topic vocabulary (Rename, Merge into, Ignore, Restore on themes; since R4-3b Add alias on aspects too).
    get "jobs/topic_labels", to: "topic_labels#index", as: :topic_labels
    patch "jobs/topic_labels/:id", to: "topic_labels#rename", as: :topic_label
    %w[merge add_alias ignore restore].each do |action|
      post "jobs/topic_labels/:id/#{action}", to: "topic_labels##{action}", as: :"#{action}_topic_label"
    end
  end
  # Mission Control (System › Queue). Its base controller is System::QueueDashboardController.
  mount MissionControl::Jobs::Engine, at: "/system/queue"

  # Defines the root path route ("/")
  root "pages#home"
  # UI-2b: Home's lazy widgets (operator only, status only), one Turbo Frame each.
  get "home/:section", to: "pages#home_section", as: :home_section
end
