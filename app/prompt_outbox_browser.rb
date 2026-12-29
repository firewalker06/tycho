# frozen_string_literal: true

module TnextPromptOutboxBrowser
  SCRIPT = <<~'JS'
    window.TnextPromptOutbox = (() => {
      const prefix = "tycho-next.message-outbox:";
      const draftStorage = window.TnextDraftAttachments;
      const draftKey = key => draftStorage.metadataKey("tycho-next.draft-submission:", key);
      const draftGuardKey = (key, tab) => "tycho-next.draft-submission-fallback:" + JSON.stringify([tab, key]);
      const memory = new Map();
      const draftSubmissions = new Map();
      const events = typeof BroadcastChannel === "function" ? new BroadcastChannel(prefix) : null;
      const parse = value => {
        try { return JSON.parse(value); } catch { return null; }
      };
      const persisted = key => {
        try { return parse(localStorage.getItem(prefix + key)); } catch { return null; }
      };
      const read = key => memory.has(key) ? memory.get(key) : persisted(key);

      const activeId = key => ["active", key];
      const guardId = (key, tab) => ["draft-submission", tab, key];
      const settlementId = (key, tab) => ["settled-draft", tab, key];
      const settlementKey = (key, tab) => "tycho-next.draft-settlement:" + JSON.stringify([tab, key]);
      const cleanupPrefix = (key, tab) => ["draft-cleanup", tab, key];
      const cleanupKey = (key, tab) => "tycho-next.draft-cleanup:" + JSON.stringify([tab, key]);
      const cleanupRange = (key, tab) => {
        const prefix = cleanupPrefix(key, tab);
        return IDBKeyRange.bound(prefix, [...prefix, []]);
      };
      const version = value => {
        const id = value?.id || value?.body?.client_request_id;
        return id ? (value.outcome || "pending") + ":" + id : "";
      };

      function draftSubmission(key, includeSettled = false) {
        if (!key) return null;
        const cached = draftSubmissions.get(key);
        if (cached || !includeSettled && draftSubmissions.has(key)) return cached;
        try {
          const saved = parse(sessionStorage.getItem(draftKey(key)));
          if (saved) return saved;
        } catch {}
        try {
          const tab = draftStorage.currentTab();
          return tab ? parse(localStorage.getItem(draftGuardKey(key, tab))) : null;
        } catch { return null; }
      }

      function submissionFor(attempt) {
        return { id: attempt.body.client_request_id, draft_stamp: attempt.draft_stamp, draft_tab: attempt.draft_tab,
          draft_files_id: attempt.draft_files_id, missing_files_id: attempt.missing_files_id,
          upload_names: attempt.body.attachments?.map(file => file.filename) || attempt.upload_names,
          review_context_ids: attempt.review_context_ids };
      }

      function rememberDraftSubmission(key, value) {
        draftSubmissions.set(key, value);
        const saved = JSON.stringify(value);
        try { sessionStorage.setItem(draftKey(key), saved); }
        catch {
          try {
            if (value.draft_tab) localStorage.setItem(draftGuardKey(key, value.draft_tab), saved);
          } catch {}
        }
      }

      function forgetDraftSubmission(key, id, persist = true) {
        const submission = draftSubmission(key);
        const tab = draftStorage.currentTab();
        if (submission && submission.id !== id) return Promise.resolve(false);
        draftSubmissions.set(key, null);
        if (!persist) return Promise.resolve(false);
        return clearDraftSubmission(key, tab, id);
      }

      function clearDraftSubmission(key, tab, id) {
        let mirrorsCleared = true;
        try {
          if (parse(sessionStorage.getItem(draftKey(key)))?.id === id) sessionStorage.removeItem(draftKey(key));
        } catch { mirrorsCleared = false; }
        try {
          const fallback = draftGuardKey(key, tab);
          if (parse(localStorage.getItem(fallback))?.id === id) localStorage.removeItem(fallback);
        } catch { mirrorsCleared = false; }
        return tab ? deleteMatching(guardId(key, tab), id).then(cleared => cleared && mirrorsCleared) : Promise.resolve(mirrorsCleared);
      }

      let database;
      function attachmentStorage(mode, operation) {
        database ||= new Promise((resolve, reject) => {
          const request = indexedDB.open("tycho-next-attachment-outbox", 1);
          let blocked = false;
          request.onupgradeneeded = () => request.result.createObjectStore("attempts");
          request.onblocked = () => {
            blocked = true;
            reject(new Error("The submission database is blocked."));
          };
          request.onsuccess = () => {
            if (blocked) return request.result.close();
            request.result.onversionchange = () => {
              request.result.close();
              database = null;
            };
            resolve(request.result);
          };
          request.onerror = () => reject(request.error);
        }).catch(error => {
          database = null;
          throw error;
        });
        return database.then(db => new Promise((resolve, reject) => {
          const transaction = db.transaction("attempts", mode);
          let request;
          try { request = operation(transaction.objectStore("attempts")); }
          catch (error) {
            transaction.abort();
            reject(error);
            return;
          }
          transaction.oncomplete = () => resolve(request?.result);
          transaction.onabort = () => reject(transaction.error);
        }));
      }

      const load = (id, mode = "readonly") => attachmentStorage(mode, store => store.get(id));
      const loadForAction = id => load(id, "readwrite").catch(() => load(id));
      function deleteMatching(record, id) {
        return attachmentStorage("readwrite", store => {
          const request = store.get(record);
          request.onsuccess = () => {
            try { if (request.result?.id === id) store.delete(record); }
            catch { store.transaction.abort(); }
          };
          return request;
        }).then(() => true, () => false);
      }

      async function restoreSubmission(key, tab) {
        if (!tab || draftSubmissions.has(key)) return;
        const guard = await load(guardId(key, tab)).catch(() => null);
        if (guard && !draftSubmissions.has(key)) draftSubmissions.set(key, guard);
      }

      function localSettlement(key, tab) {
        try { return parse(localStorage.getItem(settlementKey(key, tab))); } catch { return null; }
      }

      async function settlement(key, tab, id, mode = "readonly") {
        const local = localSettlement(key, tab);
        if (mode === "readwrite" && id && local?.id === id) return local;
        const readRecord = mode === "readwrite" ? loadForAction : load;
        const stored = await readRecord(settlementId(key, tab)).catch(() => null);
        if (id) {
          if (stored?.id === id || local?.id === id) return stored?.id === id ? stored : local;
          const deferred = await readRecord([...cleanupPrefix(key, tab), id]).catch(() => null);
          return deferred || localCleanups(key, tab).find(item => item.id === id) || null;
        }
        return stored && (!local || stored.settled_at > local.settled_at) ? stored : local;
      }

      function forgetSettlement(key, tab, id) {
        if (!tab) return;
        try {
          if (localSettlement(key, tab)?.id === id) localStorage.removeItem(settlementKey(key, tab));
        } catch {}
        return deleteMatching(settlementId(key, tab), id);
      }

      function localCleanups(key, tab) {
        try {
          const saved = parse(localStorage.getItem(cleanupKey(key, tab)));
          return Array.isArray(saved) ? saved : [];
        } catch { return []; }
      }

      async function deferDraftCleanup(key, tab, receipt) {
        try {
          await attachmentStorage("readwrite", store => store.put(receipt, [...cleanupPrefix(key, tab), receipt.id]));
        } catch {
          const pending = localCleanups(key, tab).filter(item => item.id !== receipt.id);
          localStorage.setItem(cleanupKey(key, tab), JSON.stringify([...pending, receipt]));
        }
        await forgetDraftSubmission(key, receipt.id);
      }

      async function draftCleanups(key, tab) {
        const stored = await attachmentStorage("readonly", store => store.getAll(cleanupRange(key, tab)))
          .catch(() => []);
        return [...new Map([...stored, ...localCleanups(key, tab)].map(item => [item.id, item])).values()];
      }

      async function acceptedDraftFiles(key, tab, setId) {
        if (!tab) return;
        const matches = receipt => receipt?.outcome === "accepted" && receipt.draft_files_id === setId;
        let localReadable = true;
        try {
          const local = parse(localStorage.getItem(settlementKey(key, tab)));
          if (matches(local)) return { receipt: local, deferred: false };
          const saved = parse(localStorage.getItem(cleanupKey(key, tab)));
          const deferred = Array.isArray(saved) && saved.find(matches);
          if (deferred) return { receipt: deferred, deferred: true };
        } catch { localReadable = false; }

        // Check this set independently of the background cleanup list read.
        const lookup = mode => {
          let deferred;
          return attachmentStorage(mode, store => {
            const receipt = store.get(settlementId(key, tab));
            const cursor = store.openCursor(cleanupRange(key, tab));
            cursor.onsuccess = () => {
              const entry = cursor.result;
              if (!entry) return;
              if (matches(entry.value)) deferred = entry.value;
              else entry.continue();
            };
            return receipt;
          }).then(receipt => {
            if (matches(receipt)) return { receipt, deferred: false };
            if (deferred) return { receipt: deferred, deferred: true };
            return localReadable ? null : undefined;
          });
        };
        return lookup("readwrite").catch(() => lookup("readonly")).catch(() => undefined);
      }

      async function forgetDraftCleanup(key, tab, id) {
        // A guard saved before a quota or write failure can still point here.
        if (!await clearDraftSubmission(key, tab, id)) return;
        if (draftSubmissions.get(key)?.id === id) draftSubmissions.set(key, null);
        try {
          const local = localCleanups(key, tab);
          const remaining = local.filter(item => item.id !== id);
          if (remaining.length) localStorage.setItem(cleanupKey(key, tab), JSON.stringify(remaining));
          else if (local.length) localStorage.removeItem(cleanupKey(key, tab));
        } catch {}
        return deleteMatching([...cleanupPrefix(key, tab), id], id);
      }

      async function current(key, mode) {
        const readRecord = mode === "readwrite" ? loadForAction : load;
        const mirror = persisted(key);
        let active;
        try { active = await readRecord(activeId(key)); }
        catch {
          const cached = memory.get(key);
          if (mirror?.stored_files && !cached?.stored_files && cached?.body?.client_request_id === mirror.body.client_request_id) return cached;
          return mirror || cached || null;
        }
        if (mirror?.replaces === version(active)) return mirror;
        if (active) return active;
        if (mirror?.stored_files && !mirror.indexed) {
          return await readRecord(mirror.body.client_request_id).catch(() => null) || mirror;
        }
        if (!mirror) {
          const guard = draftSubmission(key);
          const tab = draftStorage.currentTab();
          // An older version could commit the payload before publishing its pointer.
          if (tab && guard?.draft_tab === tab) {
            const attempt = await readRecord(guard.id).catch(() => null);
            if (attempt?.draft_tab === tab && attempt.body?.client_request_id === guard.id) return attempt;
          }
        }
        return mirror;
      }

      function bounded(read) {
        let timer;
        const deadline = new Promise(resolve => { timer = setTimeout(resolve, 2000); });
        return Promise.race([read.catch(() => undefined), deadline]).finally(() => clearTimeout(timer));
      }

      async function hydrate(key) {
        const before = memory.get(key);
        const value = await bounded(current(key, "readonly"));
        if (value !== undefined && memory.get(key) === before) memory.set(key, value);
        return read(key);
      }

      function publish(key, value, mirror = value) {
        memory.set(key, value);
        if (mirror) {
          try { localStorage.setItem(prefix + key, JSON.stringify(mirror)); }
          catch { try { localStorage.removeItem(prefix + key); } catch {} }
        }
        events?.postMessage(key);
      }

      async function prepare(key, attempt, previous) {
        const guard = submissionFor(attempt);
        // Retry can post this attempt once it has been saved.
        // A failure to read or delete this proof must not block the request save.
        const unsubmitted = await draftStorage.takeUnsubmitted(key, guard.draft_tab, guard.draft_files_id).catch(() => null);
        let mirror;
        try {
          await attachmentStorage("readwrite", store => {
            if (guard.draft_tab) store.put(guard, guardId(key, guard.draft_tab));
            return store.put(attempt, activeId(key));
          });
          const { id, ...draft } = guard;
          mirror = attempt.body.attachments?.length ?
            { ...draft, indexed: true, stored_files: true, body: { client_request_id: id } } : attempt;
        } catch {
          // A complete request in one Web Storage entry can also survive a reload.
          mirror = { ...attempt, replaces: previous?.replaces ?? version(previous) };
          try { localStorage.setItem(prefix + key, JSON.stringify(mirror)); }
          catch {
            // Neither save committed. Preserve proof that the file set was never submitted.
            if (unsubmitted) {
              await draftStorage.saveUnsubmitted(key, guard.draft_tab, guard.draft_files_id, unsubmitted).catch(() => {});
            }
            throw new Error("The browser could not save the submission. Try again when browser storage is available.");
          }
          mirror = null;
        }
        rememberDraftSubmission(key, guard);
        publish(key, attempt, mirror);
      }

      const locked = (key, change) => navigator.locks
        ? navigator.locks.request(prefix + key, change)
        : Promise.resolve().then(change);

      function begin(key, attempt, retry, send, reconcile) {
        return locked(key, async () => {
          // A paused background read must not be the source of truth for Send.
          const previous = await current(key, "readwrite");
          if (retry && previous?.stored_files) return null;
          if (retry ? previous?.body?.client_request_id !== attempt.body.client_request_id : Boolean(previous?.body)) {
            memory.set(key, previous);
            return null;
          }
          if (!retry) {
            const tab = attempt.draft_tab;
            // The composer can unlock while the durable guard still protects an accepted set.
            const guard = draftSubmission(key, true) || (tab && await loadForAction(guardId(key, tab)).catch(() => null));
            if (guard) {
              const receipt = previous?.id === guard.id && previous.outcome ? previous :
                tab && await settlement(key, tab, guard.id, "readwrite");
              if (!receipt) {
                draftSubmissions.set(key, guard);
                return null;
              }
              const cleanup = await reconcile(receipt);
              const alreadySent = receipt.outcome === "accepted" && (receipt.draft_stamp === attempt.draft_stamp ||
                receipt.draft_files_id && receipt.draft_files_id === attempt.draft_files_id ||
                receipt.review_context_ids?.some(id => attempt.review_context_ids?.includes(id)));
              if (alreadySent) return null;
              if (!cleanup?.complete) {
                if (!cleanup?.metadataCleared || !tab || receipt.outcome !== "accepted" || !receipt.draft_files_id) {
                  throw new Error("The browser could not clear the previous draft. Try again when browser storage is available.");
                }
                try { await deferDraftCleanup(key, tab, receipt); }
                catch { throw new Error("The browser could not save the previous draft cleanup. Try again when browser storage is available."); }
              }
            }
            if (previous?.settlement_pending && previous.draft_tab) {
              const { settlement_pending, ...receipt } = previous;
              try { await attachmentStorage("readwrite", store => store.put(receipt, settlementId(key, receipt.draft_tab))); }
              catch { localStorage.setItem(settlementKey(key, receipt.draft_tab), JSON.stringify(receipt)); }
            }
            await prepare(key, attempt, previous);
          }
          // The request and its guard are durable before POST starts.
          const response = send(retry ? previous : attempt);
          response.catch(() => {});
          return { response };
        });
      }

      function adopt(key, attempt) {
        return locked(key, async () => {
          const previous = await current(key, "readwrite");
          if (!previous?.body && previous?.id !== attempt.body.client_request_id) await prepare(key, attempt, previous);
          return read(key);
        });
      }

      function resolve(key, id, outcome) {
        return locked(key, async () => {
          const pending = await current(key, "readwrite");
          if (pending?.body?.client_request_id !== id) return null;
          const result = { ...submissionFor(pending), outcome, settled_at: Date.now() };
          const tab = result.draft_tab;
          try {
            await attachmentStorage("readwrite", store => {
              if (tab) store.put(result, settlementId(key, tab));
              store.delete(id); // Remove the request from the old per-ID outbox, if present.
              return store.put(result, activeId(key));
            });
          } catch {
            // The fallback request is still replayable until its receipt is saved.
            const fallback = { ...result, replaces: pending.replaces ?? version(pending) };
            try {
              if (tab) localStorage.setItem(settlementKey(key, tab), JSON.stringify(result));
              localStorage.setItem(prefix + key, JSON.stringify(fallback));
            } catch { throw new Error("The browser could not save the submission result."); }
            publish(key, fallback, null);
            return fallback;
          }
          if (tab) {
            try { localStorage.setItem(settlementKey(key, tab), JSON.stringify(result)); } catch {}
          }
          publish(key, result);
          return result;
        });
      }

      function subscribe(change) {
        const update = key => void hydrate(key).then(value => change(key, value));
        events?.addEventListener("message", event => update(event.data));
        addEventListener("storage", event => {
          if (event.storageArea === localStorage && event.key?.startsWith(prefix)) {
            const key = event.key.slice(prefix.length);
            memory.set(key, parse(event.newValue));
            update(key);
          }
        });
      }

      return { read, hydrate, begin, adopt, resolve, subscribe, localSettlement, settlement, forgetSettlement,
        draftSubmission, restoreSubmission, forgetDraftSubmission, draftCleanups, forgetDraftCleanup, acceptedDraftFiles };
    })();
  JS
end
