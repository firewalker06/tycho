# frozen_string_literal: true

module TnextSettingsDesign
  def self.status_mark(intent)
    path = case intent
           when "success" then "m5 12 4 4L19 6"
           when "neutral" then "M6 12h12"
           else "m6 6 12 12m0-12L6 18"
           end
    %(<span class="settings-status-mark" data-intent="#{intent}" aria-hidden="true"><svg class="icon" viewBox="0 0 24 24"><path d="#{path}"/></svg></span>)
  end

  def self.status_badge(label, intent)
    %(<span class="settings-status-badge ui-badge ui-status" data-intent="#{intent}">#{label}</span>)
  end

  # Scope the Tycho design system components to Settings. Palette roles follow the active theme.
  STYLE = <<~'CSS'
    :is(#settings-view, #settings-status, #skill-change-dialog) {
      --ds-background-canvas: var(--canvas);
      --ds-background-surface: var(--panel);
      --ds-background-surface-raised: color-mix(in srgb, var(--border) 14%, var(--panel));
      --ds-background-surface-sunken: var(--sunken, #1e2029);
      --ds-text-primary: var(--ink);
      --ds-text-muted: var(--muted);
      --ds-text-inverse: var(--theme-inverse, var(--canvas));
      --ds-border-default: var(--border);
      --ds-border-subtle: var(--subtle-border);
      --ds-action-brand: var(--theme-accent, var(--accent));
      --ds-action-brand-subtle: var(--selected);
      --ds-action-neutral-hover: color-mix(in srgb, var(--border) 24%, var(--panel));
      --ds-feedback-info: var(--theme-info, #8be9fd);
      --ds-feedback-success: var(--theme-success, #50fa7b);
      --ds-feedback-warning: var(--theme-warning, #ffb86c);
      --ds-feedback-danger: var(--theme-danger, #ff5555);
      --ds-focus-ring: var(--accent);
      --ds-font-size-2: .8125rem;
      --ds-font-size-3: .875rem;
      --ds-line-body: 1.5;
      --ds-weight-medium: 600;
      --ds-weight-bold: 750;
      --ds-space-1: .25rem;
      --ds-space-2: .5rem;
      --ds-space-3: .75rem;
      --ds-space-4: 1rem;
      --ds-space-5: 1.5rem;
      --ds-space-6: 2rem;
      --ds-control-height-md: 2.75rem;
      --ds-radius-sm: .375rem;
      --ds-radius-md: .5rem;
      --ds-radius-lg: .75rem;
      --ds-shadow-overlay: var(--shadow);
      --ds-focus-width: 2px;
      --ds-focus-offset: 2px;
      --ds-duration-fast: 100ms;
      --ds-ease-standard: cubic-bezier(.2, 0, 0, 1);
    }

    :root[data-appearance="light"] :is(#settings-view, #settings-status, #skill-change-dialog) {
      --ds-background-surface-sunken: var(--sunken, var(--canvas));
      --ds-feedback-info: var(--theme-info, #40536b);
      --ds-feedback-success: var(--theme-success, #365427);
      --ds-feedback-warning: var(--theme-warning, #795023);
      --ds-feedback-danger: var(--theme-danger, #8c3045);
    }

    #settings-view {
      --settings-sticky-top: var(--shell-header-height, 65px);
      --settings-jump-clearance: calc(var(--settings-sticky-top) + 4rem);
      display: grid;
      align-content: start;
      grid-template-columns: minmax(0, 1fr);
      gap: var(--ds-space-3);
      padding: var(--ds-space-3) 0 var(--ds-space-6);
      line-height: var(--ds-line-body);
    }

    #settings-view .ui-section-nav {
      position: sticky;
      z-index: 3;
      top: var(--settings-sticky-top);
      display: flex;
      min-width: 0;
      overflow-x: auto;
      overscroll-behavior-inline: contain;
      scrollbar-width: none;
      padding: 3px;
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      background: var(--ds-background-surface-sunken);
    }

    #settings-view .ui-section-nav button {
      flex: 1 0 max-content;
      padding-inline: var(--ds-space-3);
      border-color: transparent;
      background: transparent;
      color: var(--ds-text-muted);
      font-weight: 500;
      line-height: 1.2;
      white-space: nowrap;
    }

    #settings-view .ui-section-nav button[aria-current="location"] {
      background: var(--ds-action-brand-subtle);
      color: var(--ds-action-brand);
    }

    #settings-view .ui-section-nav button:focus-visible { outline-offset: -2px; }

    #settings-view .settings-section {
      display: grid;
      align-content: start;
      min-width: 0;
      gap: var(--ds-space-5);
      overflow-wrap: anywhere;
      scroll-margin-block-start: var(--settings-jump-clearance);
    }

    #settings-view .ui-heading {
      margin: 0;
      font-size: 1rem;
      font-weight: var(--ds-weight-bold);
      line-height: 1.4;
    }

    #settings-view :is(h3, h4) {
      margin: 0 0 var(--ds-space-2);
      font-size: 1rem;
      font-weight: var(--ds-weight-bold);
    }

    #settings-view :where(.ui-surface, .configuration-card, #setup-quick-default,
                         #settings-automation details:not(.settings-harness-menu), .skill-install-row, #notification-debugger) {
      min-width: 0;
      border: 1px solid var(--ds-border-subtle);
      border-radius: var(--ds-radius-lg);
      background: var(--ds-background-surface);
    }

    #settings-view .settings-section-card {
      display: grid;
      grid-template-columns: minmax(0, 1fr);
      gap: var(--ds-space-3);
      padding: var(--ds-space-3);
      border-color: var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      box-shadow: 0 12px 32px color-mix(in srgb, var(--ds-background-canvas) 58%, transparent);
    }

    #settings-view :is(.configuration-card, #setup-quick-default) {
      padding: var(--ds-space-3);
      background: var(--ds-background-surface-raised);
    }

    #settings-view .settings-control-row {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: var(--ds-space-3);
      min-width: 0;
    }

    #settings-view .settings-control-row h3 { margin: 0; }

    #settings-view .settings-connection-row {
      line-height: 1.4;
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      gap: var(--ds-space-3);
      min-height: var(--ds-control-height-md);
    }

    #settings-view .settings-connection-row > div { flex: 1 1 12rem; min-width: 0; }
    #settings-view .settings-connection-row > button { margin-inline-start: auto; }
    #settings-view .settings-connection-row strong { display: block; white-space: nowrap; text-overflow: ellipsis; overflow: hidden; }
    #settings-view .settings-url { overflow-wrap: anywhere; }

    #settings-view .server-url {
      display: block;
      overflow: hidden;
      text-overflow: ellipsis;
      white-space: nowrap;
    }

    #settings-view .settings-url {
      margin: 0;
      font-size: var(--ds-font-size-3);
    }

    #settings-view .settings-section p { color: var(--ds-text-muted); }
    #settings-view :is(.configuration-card, #setup-quick-default, #settings-appearance) { margin-block: 0; }
    #settings-view .settings-config-grid {
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(min(100%, 18rem), 1fr));
      gap: var(--ds-space-3);
      align-items: start;
    }

    #settings-view .settings-appearance-columns > section { min-width: 0; }

    #settings-view #settings-appearance {
      display: grid;
      gap: var(--ds-space-3);
    }

    #settings-view .appearance-startup textarea { width: 100%; }

    #settings-view .settings-section summary {
      min-height: var(--ds-control-height-md);
      padding: var(--ds-space-2);
      border-radius: var(--ds-radius-sm);
      cursor: pointer;
    }

    #settings-view :is(button, summary):not(:disabled):hover {
      background-color: var(--ds-action-neutral-hover);
    }

    #settings-view .settings-section :is(button, summary, input, select, textarea, a) {
      scroll-margin-block-start: var(--settings-jump-clearance);
    }

    :is(#settings-view, #settings-status, #skill-change-dialog) :focus-visible {
      outline: var(--ds-focus-width) solid var(--ds-focus-ring);
      outline-offset: var(--ds-focus-offset);
    }

    :is(#settings-view, #settings-status, #skill-change-dialog)
      :is(button, .ui-button) {
      min-height: var(--ds-control-height-md);
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      background: var(--ds-background-surface);
      color: var(--ds-text-primary);
      padding: var(--ds-space-2) var(--ds-space-3);
      font: inherit;
      font-weight: var(--ds-weight-medium);
      overflow-wrap: anywhere;
    }

    :is(#settings-view, #settings-status, #skill-change-dialog)
      :is(button[data-variant="brand"], button[type="submit"]:not([value="cancel"], [value="confirm"])) {
      border-color: var(--ds-action-brand);
      background: var(--ds-action-brand);
      color: var(--ds-text-inverse);
    }

    :is(#settings-view, #settings-status, #skill-change-dialog)
      :is(button[data-variant="brand"], button[type="submit"]:not([value="cancel"], [value="confirm"])):not(:disabled):hover {
      background: var(--ds-action-brand);
      box-shadow: inset 0 0 0 1px currentColor;
    }

    #settings-view button:disabled { cursor: not-allowed; }
    #settings-view :is([data-variant="danger"], [data-intent="danger"], [role="alert"]) {
      color: var(--ds-feedback-danger);
    }

    #settings-view :is(label, legend) { font-weight: var(--ds-weight-medium); }
    #settings-view :is(select, textarea, input:not([type="radio"], [type="checkbox"], [type="range"], [type="hidden"])) {
      min-width: 0;
      min-height: var(--ds-control-height-md);
      max-width: 100%;
      padding: var(--ds-space-2) var(--ds-space-3);
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      background: var(--ds-background-surface-sunken);
      color: var(--ds-text-primary);
      font: inherit;
      font-size: max(1rem, 1em);
    }

    #settings-view textarea { resize: vertical; }
    #settings-view .ui-input::placeholder { color: var(--ds-text-muted); opacity: .78; }
    :root[data-appearance="light"] #settings-view .ui-input::placeholder { opacity: 1; }
    #settings-view .settings-fact-copy { border: 0; background: transparent; padding-inline: 0; }
    #settings-view .settings-facts div { background: var(--ds-background-surface-sunken); }
    #settings-view .ui-alert {
      padding: var(--ds-space-3);
      background: var(--ds-background-surface-raised);
      border: 1px solid var(--ds-border-subtle);
      border-inline-start: 3px solid var(--ds-feedback-info);
      border-radius: var(--ds-radius-md);
    }

    #settings-view .ui-alert[data-intent="warning"] { border-inline-start-color: var(--ds-feedback-warning); }
    #settings-view .settings-state-message:not([hidden]) {
      display: grid;
      grid-template-columns: auto minmax(0, 1fr);
      gap: var(--ds-space-3);
      margin-block: var(--ds-space-3);
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-lg);
      color: var(--ds-text-muted);
      line-height: var(--ds-line-body);
    }
    #settings-view .settings-state-message .ui-alert__icon {
      display: grid; place-items: center; width: 1.5rem; height: 1.5rem;
      border: 1px solid currentColor; border-radius: 50%;
      color: var(--ds-feedback-warning); font-size: .75rem; font-weight: var(--ds-weight-bold);
    }
    #settings-view .settings-state-message .ui-alert__title {
      display: block; margin-bottom: var(--ds-space-1);
      color: var(--ds-text-primary); font-weight: var(--ds-weight-bold);
    }
    :root[data-appearance="light"] #settings-view .settings-state-message[data-intent="warning"] {
      border-inline-start: 4px solid var(--ds-feedback-warning);
    }
    #settings-view .ui-alert:empty { display: none; }
    #settings-view .settings-feedback:not(:empty) { padding: var(--ds-space-2) var(--ds-space-3); }
    #settings-view :is(.server-menu > div, dialog, .settings-feedback):not(:empty) {
      box-shadow: var(--ds-shadow-overlay);
    }

    #settings-view .settings-copy-url, #settings-view .server-menu button {
      display: inline-flex;
      align-items: center;
      gap: var(--ds-space-2);
      border-color: transparent;
    }

    #settings-view #settings-connection-details > summary {
      align-content: center;
      padding-inline: 0;
    }

    #settings-view #notification-debugger {
      border: 0;
      background: transparent;
    }
    #settings-view #notification-debugger > summary { padding-inline: 0; }

    #settings-view .server-card { position: relative; }
    #settings-view .server-list-menu {
      position: absolute;
      inset-block-start: var(--ds-space-3);
      inset-inline-end: var(--ds-space-3);
    }

    #settings-view .server-count {
      display: flex;
      align-items: center;
      min-height: var(--ds-control-height-md);
      margin: 0 0 22px;
      padding-inline-end: 52px;
      font-size: var(--ds-font-size-3);
    }

    #settings-view .server-list {
      display: grid;
      gap: var(--ds-space-2);
      padding: 0;
      margin: 0;
      list-style: none;
    }

    #settings-view .server-row {
      min-width: 0;
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-md);
    }

    #settings-view .server-row-main {
      display: grid;
      grid-template-columns: auto minmax(0, 1fr) auto;
      align-items: center;
      gap: 10px;
      padding: 6px 10px;
    }

    #settings-view [data-server-row="local"] .server-row-main { align-items: start; }
    #settings-view .server-row-info { min-width: 0; }
    #settings-view .server-url { color: var(--ds-text-muted); font-size: var(--ds-font-size-2); }
    #settings-view .server-url[data-intent="warning"] { color: var(--ds-feedback-warning); }

    #settings-view .server-row-actions, #settings-view .server-status {
      display: flex;
      align-items: center;
      flex-wrap: wrap;
      gap: var(--ds-space-2);
    }

    #settings-view .server-status { margin-top: var(--ds-space-1); }
    #settings-view .server-status-icon {
      display: grid;
      place-items: center;
      width: 34px;
      height: 34px;
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      background: var(--ds-background-surface-raised);
    }

    #settings-view :is(.server-status-chip, .settings-status-badge) {
      --status-ink: var(--ds-text-muted);
      padding: 3px 7px;
      border: 1px solid color-mix(in srgb, var(--status-ink) 40%, var(--ds-border-subtle));
      border-radius: 999px;
      background: color-mix(in srgb, var(--status-ink) 15%, var(--ds-background-surface));
      color: var(--status-ink);
      font-size: var(--ds-font-size-2);
      font-weight: var(--ds-weight-medium);
    }

    #settings-view .settings-status-mark {
      display: grid;
      width: 34px;
      height: 34px;
      place-items: center;
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      background: var(--ds-background-surface-raised);
    }

    #settings-view .settings-status-mark .icon { width: 18px; height: 18px; }
    #settings-view .settings-status-badge[data-intent="success"] { --status-ink: var(--ds-feedback-success); }
    #settings-view .settings-status-badge[data-intent="warning"] { --status-ink: var(--ds-feedback-warning); }
    #settings-view .settings-status-badge[data-intent="danger"] { --status-ink: var(--ds-feedback-danger); }
    #settings-view .settings-status-mark[data-intent="success"] { color: var(--ds-feedback-success); }
    #settings-view .settings-status-mark[data-intent="warning"] { color: var(--ds-feedback-warning); }
    #settings-view .settings-status-mark[data-intent="danger"] { color: var(--ds-feedback-danger); }

    #settings-view .settings-list-heading h3 { margin: 0; font-size: var(--ds-font-size-2); text-transform: uppercase; }
    #settings-view .settings-list-heading p { margin: 0; font-size: var(--ds-font-size-3); }
    #settings-view .settings-harness-heading {
      display: grid;
      grid-template-columns: minmax(0, 1fr) auto;
      gap: var(--ds-space-2);
    }
    #settings-view .settings-harness-heading button { font-size: var(--ds-font-size-2); }
    #settings-view .settings-loop-card { border-color: var(--ds-border-default); background: var(--ds-background-surface); }
    #settings-view .settings-loop-card > summary {
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: var(--ds-space-2);
      padding: 0;
      list-style: none;
    }
    #settings-view .settings-loop-card > summary::-webkit-details-marker { display: none; }
    #settings-view .settings-loop-card small { display: block; color: var(--ds-text-muted); font-size: var(--ds-font-size-3); }
    #settings-view .settings-harness-card {
      position: relative;
      min-width: 0;
      margin-block-end: var(--ds-space-2);
    }

    #settings-view .settings-harness-card > details[data-harness] { border-color: var(--ds-border-default); }
    #settings-view .settings-harness-card > details[data-harness] > summary {
      display: grid;
      grid-template-columns: auto minmax(0, 1fr) auto;
      align-items: center;
      gap: var(--ds-space-2);
      min-height: 66px;
      padding: var(--ds-space-3) calc(44px + var(--ds-space-3)) var(--ds-space-3) var(--ds-space-3);
      list-style: none;
    }

    #settings-view .settings-harness-card > details[data-harness] > summary::-webkit-details-marker { display: none; }
    #settings-view .settings-harness-card .settings-status-badge[data-intent="danger"] {
      color: color-mix(in srgb, var(--status-ink) 60%, var(--ds-text-primary));
    }
    #settings-view .settings-harness-identity { display: grid; min-width: 0; }
    #settings-view .settings-harness-identity strong { overflow-wrap: anywhere; }
    @media (max-width: 480px) {
      #settings-view .settings-harness-card > details[data-auth-attention] > summary {
        grid-template-columns: auto minmax(0, 1fr);
      }
      #settings-view .settings-harness-card > details[data-auth-attention] > summary > .settings-status-badge {
        grid-column: 2;
        justify-self: start;
      }
    }
    #settings-view .settings-harness-identity span {
      display: -webkit-box;
      -webkit-box-orient: vertical;
      -webkit-line-clamp: 2;
      overflow: hidden;
      color: var(--ds-text-muted);
      font-size: var(--ds-font-size-3);
    }
    #settings-view .settings-harness-card details[open] .settings-harness-identity span { display: none; }
    #settings-view .settings-harness-diagnostics { padding: var(--ds-space-3); border-top: 1px solid var(--ds-border-subtle); }
    #settings-view .settings-harness-card .settings-harness-menu {
      position: absolute;
      inset-block-start: 11px;
      inset-inline-end: var(--ds-space-2);
      border: 0;
      background: transparent;
    }

    #settings-view .skill-install-row {
      border-color: var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      background: var(--ds-background-surface);
    }
    #settings-view .skill-install-actions, #settings-view .settings-icon-action {
      display: flex;
      align-items: center;
      gap: var(--ds-space-2);
    }
    #settings-view .skill-install-actions { justify-content: flex-end; flex-wrap: wrap; }
    #settings-view .skill-install-row p { font-size: var(--ds-font-size-3); }

    #settings-view .server-status[data-health="online"] > strong,
    #settings-view .server-status-chip[data-intent="success"] { --status-ink: var(--ds-feedback-success); }
    #settings-view .server-status-icon[data-health="online"] { color: var(--ds-feedback-success); }
    #settings-view .server-status[data-health="token_required"] > strong,
    #settings-view .server-status-chip[data-intent="warning"] { --status-ink: var(--ds-feedback-warning); }
    #settings-view .server-status-icon[data-health="token_required"] { color: var(--ds-feedback-warning); }
    #settings-view .server-status[data-health="offline"] > strong { --status-ink: var(--ds-feedback-danger); }
    #settings-view .server-status-icon[data-health="offline"] { color: var(--ds-feedback-danger); }

    #settings-view .server-copy, #settings-view .server-menu > summary {
      display: grid;
      place-items: center;
      width: var(--ds-control-height-md);
      min-height: var(--ds-control-height-md);
      padding: 0;
    }

    #settings-view [data-server-menu]:not(.server-list-menu) { position: relative; }
    #settings-view .server-menu > summary { color: var(--ds-text-muted); list-style: none; }
    #settings-view .server-menu[open] > summary { background: var(--ds-background-surface-raised); }
    #settings-view .server-menu > summary::-webkit-details-marker { display: none; }
    #settings-view [data-server-row="local"] .server-copy { border-color: transparent; }
    #settings-view .server-menu > div {
      position: absolute;
      z-index: 2;
      top: calc(100% + var(--ds-space-1));
      right: 0;
      display: grid;
      width: max-content;
      min-width: min(190px, 85vw);
      max-width: min(15rem, 85vw);
      padding: var(--ds-space-1);
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-md);
      background: var(--ds-background-surface);
    }
    #settings-view .server-menu button { text-align: start; font-size: var(--ds-font-size-2); text-transform: uppercase; }
    #settings-view .server-menu small {
      padding: 0 var(--ds-space-2) var(--ds-space-2);
      color: var(--ds-text-muted);
      font-size: var(--ds-font-size-2);
    }
    #settings-view .server-add-fields {
      display: grid;
      grid-template-columns: minmax(0, .45fr) minmax(0, 1fr) minmax(0, .6fr);
      gap: var(--ds-space-2);
    }
    #settings-view .server-form-heading {
      display: flex;
      flex-wrap: wrap;
      justify-content: space-between;
      gap: var(--ds-space-2);
      padding-block: var(--ds-space-2) var(--ds-space-1);
      border-bottom: 1px solid var(--ds-border-subtle);
      font-size: var(--ds-font-size-2);
    }
    #settings-view .server-form-heading strong { text-transform: uppercase; }
    #settings-view .server-form-heading span { color: var(--ds-text-muted); font-size: var(--ds-font-size-3); }
    #settings-view .server-add-fields label { font-size: var(--ds-font-size-2); }
    #settings-view .server-add-fields p { margin-block: var(--ds-space-1) 0; }
    #settings-view .server-add-form { border: 0; padding: 0; margin: 0; }
    #settings-view .server-row .server-form { margin: 0 var(--ds-space-3) var(--ds-space-3); }

    dialog.settings-dialog, #settings-view dialog.settings-dialog {
      width: min(28rem, calc(100% - 2 * var(--ds-space-4)));
      max-height: calc(100% - 2 * var(--ds-space-4));
      padding: var(--ds-space-5);
      border: 1px solid var(--ds-border-default);
      border-radius: var(--ds-radius-lg);
      background: var(--ds-background-surface);
      color: var(--ds-text-primary);
      box-shadow: var(--ds-shadow-overlay);
    }

    dialog.settings-dialog::backdrop { background: rgb(0 0 0 / 62%); }
    dialog.settings-dialog form { display: grid; gap: var(--ds-space-3); }
    dialog.settings-dialog :is(h2, h3) { margin: 0; }

    @media (max-width: 1099px) {
      #settings-view {
        --settings-sticky-top: 0px;
        padding-block-start: 0;
      }
    }

    @media (max-width: 639px) {
      #settings-view .server-add-fields { grid-template-columns: 1fr; }
      #settings-view .server-url { white-space: normal; }
      #settings-view .skill-install-row { grid-template-columns: auto minmax(0, 1fr); align-items: start; }
      #settings-view .skill-install-actions { grid-column: 2; }
    }

    @media (prefers-reduced-motion: no-preference) {
      #settings-view button {
        transition: background-color var(--ds-duration-fast) var(--ds-ease-standard);
      }
    }
  CSS
end
