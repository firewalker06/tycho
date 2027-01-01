# frozen_string_literal: true

module TnextDisplayTimeBrowser
  SCRIPT = <<~'JS'
    function relativeTime(seconds) {
      if (seconds < 60) return seconds + "s";
      const minutes = Math.round(seconds / 60);
      if (minutes < 60) return minutes + "m";
      const hours = Math.round(minutes / 60);
      if (hours < 24) return hours + "h";
      const days = Math.round(hours / 24);
      if (days < 30) return days + "d";
      const months = Math.round(days / 30);
      if (months < 12) return months + "mo";
      return Math.round(months / 12) + "y";
    }

    function mountDisplayTime(request) {
      const device = Intl.DateTimeFormat().resolvedOptions().timeZone;
      const selector = "time[datetime], [data-display-zone]";
      let selected, clock, today, yesterday, saving = false;

      function wall(date) {
        const parts = Object.fromEntries(clock.formatToParts(date).map(part => [part.type, part.value]));
        return parts.year + "-" + parts.month + "-" + parts.day + "T" + parts.hour + ":" + parts.minute + ":" + parts.second;
      }

      function instant(value, original) {
        if (original && wall(new Date(original)).slice(0, 16) === value) return original;
        const target = Date.parse(value + "Z");
        let guess = target;
        for (let attempt = 0; attempt < 4; attempt++) {
          const difference = target - Date.parse(wall(new Date(guess)) + "Z");
          if (!difference) return new Date(guess).toISOString();
          guess += difference;
        }
        throw new Error("This time does not exist in " + (selected || device) + ". Choose another time.");
      }

      function render(node) {
        if (node.matches("[data-display-zone]")) {
          if (!node.options.length) {
            node.add(new Option("Device default (" + device + ")", ""));
            const zones = new Set(["UTC", ...Intl.supportedValuesOf("timeZone")]);
            for (const zone of zones) node.add(new Option(zone, zone));
          }
          if (selected && ![...node.options].some(item => item.value === selected)) node.add(new Option(selected, selected));
          node.value = selected || "";
          node.disabled = saving;
          return;
        }
        const date = new Date(node.dateTime);
        if (!Number.isFinite(date.getTime())) return;
        const [day, time] = wall(date).split("T");
        node.title = day + " " + time + " " + (selected || device);
        if (node.matches("[data-now-age], [data-agent-age]")) return;
        if (node.hasAttribute("data-delegation-time")) {
          const age = relativeTime(Math.max(0, Math.round((Date.now() - date.getTime()) / 1000)));
          if (node.textContent !== age) node.textContent = age;
          return;
        }
        const label = day === today ? "Today" : day === yesterday ? "Yesterday" : day;
        const text = label + " " + time.slice(0, node.closest("[data-task-queue]") ? 8 : 5);
        if (node.textContent !== text) node.textContent = text;
      }

      function refreshDay(force = false) {
        const day = wall(new Date()).slice(0, 10);
        if (!force && today === day) {
          document.querySelectorAll("time[data-delegation-time]").forEach(render);
          return;
        }
        today = day;
        yesterday = new Date(Date.parse(day + "T00:00:00Z") - 86400000).toISOString().slice(0, 10);
        document.querySelectorAll(selector).forEach(render);
      }

      function apply(zone) {
        if (clock && selected === zone) return;
        try {
          clock = new Intl.DateTimeFormat("en-GB", { timeZone: zone || device, year: "numeric", month: "2-digit",
            day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23" });
        } catch (error) {
          if (zone && error instanceof RangeError) return apply(null);
          throw error;
        }
        selected = zone;
        refreshDay(true);
      }

      apply(null);
      setInterval(refreshDay, 60000);
      new MutationObserver(records => {
        for (const record of records) {
          if (record.type === "attributes" && record.target.matches(selector)) render(record.target);
          for (const node of record.addedNodes) {
            if (node.nodeType !== 1 || node.tagName === "OPTION") continue;
            if (node.matches(selector)) render(node);
            else node.querySelectorAll(selector).forEach(render);
          }
        }
      }).observe(document.body, { childList: true, subtree: true, attributeFilter: ["datetime"] });

      document.addEventListener("change", async event => {
        const input = event.target;
        if (!input.matches("[data-display-zone]")) return;
        const status = input.closest(".configuration-card").querySelector("[role=status]");
        saving = input.disabled = true;
        status.textContent = "Saving…";
        try {
          const result = await request("/settings/display-time-zone", { method: "PATCH",
            body: JSON.stringify({ time_zone: input.value || null }) });
          apply(result.time_zone);
          status.textContent = "";
          announceAction("Display time zone saved.");
        } catch (error) {
          status.textContent = error.message;
        } finally {
          saving = false;
          document.querySelectorAll("[data-display-zone]").forEach(render);
        }
      });
      return { apply, wall, instant };
    }

  JS
end
