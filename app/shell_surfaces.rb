# frozen_string_literal: true

module TnextShellSurfaces
  STYLE = <<~CSS
    [data-action-strip] {
      display: flex; flex-wrap: nowrap; align-items: center; gap: 8px; min-width: 0;
      overflow-x: auto; scrollbar-width: none; overscroll-behavior-inline: contain;
      padding: 3px; scroll-padding-inline: 6px;
    }
    [data-action-strip] > :not([hidden]) { flex: none; white-space: nowrap; }
    [data-action-strip][data-strip-scrolled] { mask-image: linear-gradient(to right, transparent, black 16px); }
    [data-action-strip]:focus-visible { outline-offset: -2px; }
    [data-edge-flyout][popover] {
      position: fixed; inset: auto; margin: 0; min-width: 0; max-width: none;
      color: var(--ink); background: var(--panel); overflow: auto; overscroll-behavior: contain;
      white-space: normal; overflow-wrap: anywhere;
    }
    [data-edge-flyout][popover]:not(:popover-open) { display: none; }
    @media (prefers-reduced-motion: no-preference) {
      [data-edge-flyout]:popover-open { animation: flyout-in 120ms ease-out; }
      @keyframes flyout-in { from { opacity: 0; } }
    }
  CSS

  SCRIPT = <<~JS
    (() => {
      const stripSelector = "[data-action-strip]";
      const panelSelector = "[data-edge-flyout]";
      const disclosureSelector = "details:has(> " + panelSelector + ")";
      let openDisclosure;

      function updateStrip(strip) {
        if (!strip.clientWidth) return;
        const scrollable = strip.scrollWidth > strip.clientWidth + 1;
        if (scrollable) strip.tabIndex = 0;
        else strip.removeAttribute("tabindex");
        strip.toggleAttribute("data-strip-scrolled", scrollable && strip.scrollLeft > 1);
      }

      function positionFlyout() {
        if (!openDisclosure?.isConnected || !openDisclosure.open) return;
        const panel = openDisclosure.querySelector(panelSelector);
        const trigger = openDisclosure.querySelector("summary");
        const anchor = trigger.getBoundingClientRect();
        const viewport = window.visualViewport;
        const root = getComputedStyle(document.documentElement);
        const inset = name => Math.max(8, parseFloat(root.getPropertyValue(name)) || 0);
        const bounds = openDisclosure.closest("[data-flyout-bounds]")?.getBoundingClientRect();
        const left = Math.max((viewport?.offsetLeft || 0) + inset("--left"), bounds?.left ?? 0);
        const right = Math.min((viewport?.offsetLeft || 0) + (viewport?.width || innerWidth) - inset("--right"), bounds?.right ?? Infinity);
        const top = (viewport?.offsetTop || 0) + inset("--top");
        const bottom = (viewport?.offsetTop || 0) + (viewport?.height || innerHeight) - inset("--bottom");
        if (anchor.bottom < top || anchor.top > bottom) return closeFlyout(openDisclosure);
        const width = Math.min(Number(panel.dataset.edgeFlyout), right - left);
        const above = Math.max(0, anchor.top - top - 5);
        const below = Math.max(0, bottom - anchor.bottom - 5);
        panel.style.width = width + "px";
        const upward = panel.scrollHeight > below && above > below;
        panel.style.maxHeight = "min(" + (upward ? above : below) + "px, var(--flyout-max-height, 100dvh))";
        panel.style.left = Math.max(left, Math.min(anchor.right - width, right - width)) + "px";
        panel.style.top = (upward ? anchor.top - 5 - panel.offsetHeight : anchor.bottom + 5) + "px";
      }

      function closeFlyout(disclosure, restoreFocus) {
        if (!disclosure) return;
        const panel = disclosure.querySelector(panelSelector);
        if (panel) {
          flyoutSize.unobserve(panel);
          if (panel.matches(":popover-open")) panel.hidePopover();
        }
        disclosure.open = false;
        if (openDisclosure === disclosure) openDisclosure = null;
        if (restoreFocus) disclosure.querySelector("summary").focus({ preventScroll: true });
      }

      window.dismissEdgeFlyout = () => {
        const active = document.activeElement;
        if (openDisclosure) closeFlyout(openDisclosure, openDisclosure.contains(active));
        // A details element can be open before its queued toggle event has shown the panel.
        const pending = disclosureSelector + "[open], details:has(> [data-edge-flyout]:popover-open)";
        for (const disclosure of document.querySelectorAll(pending)) {
          closeFlyout(disclosure, disclosure.contains(active));
        }
      };
      const flyoutSize = new ResizeObserver(positionFlyout);

      document.addEventListener("toggle", event => {
        const disclosure = event.target;
        if (!disclosure.matches(disclosureSelector)) return;
        if (!disclosure.open) return closeFlyout(disclosure);
        if (openDisclosure !== disclosure) closeFlyout(openDisclosure);
        const panel = disclosure.querySelector(panelSelector);
        openDisclosure = disclosure;
        if (!panel.matches(":popover-open")) panel.showPopover();
        flyoutSize.observe(panel);
        positionFlyout();
      }, true);

      document.addEventListener("pointerdown", event => {
        if (event.target.closest("dialog:modal")) return;
        if (!openDisclosure?.contains(event.target)) closeFlyout(openDisclosure);
      }, true);

      document.addEventListener("keydown", event => {
        if (event.defaultPrevented || event.ctrlKey || event.metaKey || event.altKey) return;
        const activeModal = document.activeElement?.closest("dialog:modal");
        if (event.key === "Escape" && openDisclosure?.open &&
            (activeModal ? activeModal.contains(openDisclosure) : !document.querySelector("dialog:modal"))) {
          event.preventDefault();
          closeFlyout(openDisclosure, true);
          return;
        }
        const strip = event.target.closest(stripSelector);
        if (strip && event.target === strip) {
          const position = { Home: 0, End: strip.scrollWidth, ArrowLeft: strip.scrollLeft - 44, ArrowRight: strip.scrollLeft + 44 }[event.key];
          if (position === undefined) return;
          event.preventDefault();
          strip.scrollLeft = position;
          return;
        }
        if (!openDisclosure?.contains(event.target)) return;
        if (!['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) return;
        if (event.target.matches("input, textarea, select")) return;
        const controls = [...openDisclosure.querySelector(panelSelector).querySelectorAll("a[href], button:enabled")]
          .filter(control => control.getClientRects().length);
        if (!controls.length) return;
        const index = controls.indexOf(event.target);
        const next = { Home: 0, End: controls.length - 1, ArrowDown: (index + 1) % controls.length,
          ArrowUp: index < 1 ? controls.length - 1 : index - 1 }[event.key];
        event.preventDefault();
        controls[next].focus();
      }, true);

      const strips = new ResizeObserver(entries => {
        for (const { target } of entries) updateStrip(target);
      });
      const observeStrips = node => {
        if (!node.querySelectorAll) return;
        if (node.matches?.(stripSelector)) strips.observe(node);
        for (const strip of node.querySelectorAll(stripSelector)) strips.observe(strip);
      };
      observeStrips(document);
      new MutationObserver(records => {
        for (const record of records) {
          const strip = record.target.closest(stripSelector);
          if (strip) updateStrip(strip);
          for (const node of record.removedNodes) {
            if (node.matches?.(stripSelector)) strips.unobserve(node);
            for (const removed of node.querySelectorAll?.(stripSelector) || []) strips.unobserve(removed);
          }
          for (const node of record.addedNodes) observeStrips(node);
        }
      }).observe(document.body, { subtree: true, childList: true, attributes: true, attributeFilter: ["hidden"] });

      document.addEventListener("scroll", event => {
        if (event.target.matches?.(stripSelector)) updateStrip(event.target);
        if (!event.target.closest?.(panelSelector)) positionFlyout();
      }, true);
      window.addEventListener("resize", positionFlyout);
      window.addEventListener("hashchange", () => closeFlyout(openDisclosure));
      window.visualViewport?.addEventListener("resize", positionFlyout);
      window.visualViewport?.addEventListener("scroll", positionFlyout);
    })();
  JS
end
