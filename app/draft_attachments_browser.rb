# frozen_string_literal: true

module TnextDraftAttachmentsBrowser
  SCRIPT = <<~'JS'
    window.TnextDraftAttachments = (() => {
      const name = "tycho-next-draft-attachments";
      const tabKey = "tycho-next.prompt-draft-tab";
      const departureKey = "tycho-next.prompt-draft-departure";
      const lifetime = 24 * 60 * 60 * 1000;
      const sendStateName = "tycho-next-draft-send-state";
      const databases = new Map();
      let owner;
      let releaseTab;
      let claimedTab;
      let metadataOwner;
      const mutations = new Map();
      const windowMarker = id => tabKey + ":" + id;
      const quotaMarker = windowMarker("quota:");

      // Firefox resets the name on a cross-origin return and copies only the
      // opener's current origin into a popup. Chromium copies past origins too.
      const firefox = /\bGecko\/.*\bFirefox\//.test(navigator.userAgent);
      if (firefox) window.navigation?.addEventListener("navigate", event => {
        if (event.destination.sameDocument) return;
        try {
          const id = sessionStorage.getItem(tabKey);
          const origin = new URL(event.destination.url).origin;
          if (!id || window.name !== windowMarker(id) || origin === location.origin || origin === "null") return;
          const record = JSON.stringify({ id, token: crypto.randomUUID() });
          // Record before pagehide, when a quick return can miss the storage write.
          sessionStorage.setItem(departureKey, record);
          event.signal.addEventListener("abort", () => {
            try {
              if (sessionStorage.getItem(departureKey) === record) sessionStorage.removeItem(departureKey);
            } catch {}
          }, { once: true });
        } catch {}
      });

      function returningTab(id) {
        const previous = JSON.parse(sessionStorage.getItem(departureKey) || "null");
        sessionStorage.removeItem(departureKey);
        const direct = performance.getEntriesByType("navigation")[0]?.type === "navigate";
        return firefox && direct && previous?.id === id;
      }

      // Firefox can restore identical metadata after discard or Duplicate Tab.
      // Keep that metadata under its old ID until ownership can be established.
      function isolate(previous) {
        if (previous) {
          try { sessionStorage.setItem("tycho-next.prompt-draft-unclaimed:" + previous, "1"); } catch {}
        }
        return "isolated:" + crypto.randomUUID();
      }

      const metadataKey = (prefix, key) => metadataOwner?.startsWith("isolated:") ? prefix + metadataOwner + ":" + key : prefix + key;
      // Keep this record outside the outbox and draft database so each can fail independently.
      const unsubmittedId = (key, tab, setId) => [tab, key, setId];

      function saveUnsubmitted(key, tab, setId, record) {
        return use("readwrite", store => store.put(record, unsubmittedId(key, tab, setId)), sendStateName);
      }

      function isUnsubmitted(key, tab, setId) {
        if (!tab || !setId) return Promise.resolve(false);
        return boundedRead(use("readonly", store => store.get(unsubmittedId(key, tab, setId)), sendStateName))
          .then(record => record?.expiresAt > Date.now());
      }

      async function takeUnsubmitted(key, tab, setId) {
        if (!tab || !setId) return null;
        let record;
        await use("readwrite", store => {
          const id = unsubmittedId(key, tab, setId);
          const request = store.get(id);
          request.onsuccess = () => {
            record = request.result;
            if (record) store.delete(id);
          };
        }, sendStateName);
        return record;
      }

      function renewUnsubmitted(key, tab, setId, expiresAt) {
        if (!tab || !setId || !expiresAt) return;
        return use("readwrite", store => {
          const id = unsubmittedId(key, tab, setId);
          const request = store.get(id);
          request.onsuccess = () => {
            if (request.result?.expiresAt < expiresAt) store.put({ expiresAt }, id);
          };
        }, sendStateName).catch(() => {});
      }

      function quotaTab() {
        const reloading = performance.getEntriesByType("navigation")[0]?.type === "reload";
        if (window.opener || !(reloading || document.wasDiscarded === true || owner) || !window.name.startsWith(quotaMarker)) return null;
        const id = window.name.slice(quotaMarker.length);
        return /^isolated:[0-9a-f-]{36}$/.test(id) ? id : null;
      }

      function claimTab() {
        return new Promise(resolve => {
          const claim = id => navigator.locks.request(tabKey + ":" + id, { ifAvailable: true }, lock => {
            if (!lock) return claim(metadataOwner = isolate(id));
            try {
              if (sessionStorage.getItem(tabKey) !== id) sessionStorage.setItem(tabKey, id);
              window.name = windowMarker(id);
            } catch (error) {
              if (error.name !== "QuotaExceededError" || !id.startsWith("isolated:")) throw error;
              // An owned reload or discard can reuse this name if the session store was full.
              window.name = quotaMarker + id;
            }
            claimedTab = id;
            return new Promise(release => {
              releaseTab = release;
              resolve(id);
            });
          });
          try {
            const id = sessionStorage.getItem(tabKey);
            const returned = returningTab(id);
            const copy = Boolean(window.opener) || Boolean(id && window.name !== windowMarker(id) && !returned);
            // A browser restore can finish populating sessionStorage after startup.
            // Only a proven legacy tab can read the old unscoped metadata.
            metadataOwner = quotaTab() || (copy || !id ? isolate(id) : id);
            if (window.opener) window.opener = null;
            if (navigator.locks) claim(metadataOwner).catch(() => resolve(null));
            else resolve(null);
          } catch {
            metadataOwner = isolate();
            resolve(null);
          }
        });
      }

      addEventListener("pagehide", () => {
        claimedTab = null;
        releaseTab?.();
      });
      addEventListener("pageshow", event => {
        if (event.persisted && owner) owner = claimTab();
      });
      const tab = () => owner ||= claimTab();
      void tab();

      function open(databaseName) {
        if (databases.has(databaseName)) return databases.get(databaseName);
        const opening = new Promise((resolve, reject) => {
          const request = indexedDB.open(databaseName, 1);
          request.onupgradeneeded = () => {
            const store = request.result.createObjectStore("drafts");
            store.createIndex("expiry", "expiresAt");
          };
          let blocked = false;
          request.onblocked = () => {
            blocked = true;
            reject(new Error("The draft database is blocked."));
          };
          request.onerror = () => reject(request.error);
          request.onsuccess = () => {
            const db = request.result;
            if (blocked) return db.close();
            db.onclose = db.onversionchange = () => {
              db.close();
              databases.delete(databaseName);
            };
            resolve(db);
          };
        }).catch(error => {
          databases.delete(databaseName);
          throw error;
        });
        databases.set(databaseName, opening);
        return opening;
      }

      async function use(mode, operation, databaseName = name) {
        const db = await open(databaseName);
        return new Promise((resolve, reject) => {
          const transaction = db.transaction("drafts", mode);
          let request;
          try {
            request = operation(transaction.objectStore("drafts"));
          } catch (error) {
            transaction.abort();
            reject(error);
            return;
          }
          transaction.oncomplete = () => resolve(request?.result);
          transaction.onabort = () => reject(transaction.error);
        });
      }

      async function forDraft(key, mode, operation) {
        const id = await tab();
        if (id) return use(mode, store => operation(store, [id, key]));
      }

      function sweep(databaseName) {
        return use("readwrite", store => {
          const request = store.index("expiry").openCursor(IDBKeyRange.upperBound(Date.now()));
          request.onsuccess = () => {
            const cursor = request.result;
            if (!cursor) return;
            // Older clients included draft metadata in the file expiry index.
            if (databaseName === name && cursor.primaryKey[2] === "metadata") cursor.update({ draft: cursor.value.draft });
            else cursor.delete();
            cursor.continue();
          };
        }, databaseName).catch(() => {});
      }

      function sweepExpired() {
        void sweep(name);
        void sweep(sendStateName);
      }

      sweepExpired();
      addEventListener("pageshow", event => { if (event.persisted) sweepExpired(); });

      const expires = () => Date.now() + lifetime;
      const fileId = (record, index) => record.fileIds?.[index] || record.setId + ":" + index;

      function boundedRead(read) {
        // A stalled database must not hold the composer in its restoring state.
        let timeout;
        const limit = new Promise(resolve => { timeout = setTimeout(() => resolve(null), 2000); });
        return Promise.race([read.catch(() => null), limit]).finally(() => clearTimeout(timeout));
      }

      function read(key, setId, fileIds) {
        return boundedRead(forDraft(key, "readonly", (store, id) => store.get(id)).then(record => {
          if (!record || record.expiresAt <= Date.now() || !Array.isArray(record.files)) return null;
          if (!fileIds && record.setId !== setId) return null;
          const available = new Map();
          record.files.forEach((file, index) => {
            if (file instanceof File) available.set(fileId(record, index), file);
          });
          // The current manifest selects only files the user kept. A failed
          // replacement can leave a previous snapshot with some of these IDs.
          const ids = (fileIds || [...available.keys()]).filter(id => available.has(id));
          return { ids, files: ids.map(id => available.get(id)), expiresAt: record.expiresAt };
        }));
      }

      const metadataId = id => [...id, "metadata"];
      const manifestId = id => [...id, "manifest"];
      const discardId = id => [...id, "discard"];
      const draftRevision = draft => draft?.draft_files_revision || 0;

      function readMetadata(key, session, clearSession) {
        const records = forDraft(key, "readonly", (store, id) =>
          store.getAll(IDBKeyRange.bound(discardId(id), metadataId(id))));
        return boundedRead(records).then(values => {
          const record = values?.find(value => value.manifest);
          const manifest = record?.manifest;
          const discard = values?.find(value => value.discardRevision)?.discardRevision;
          const revision = draftRevision(manifest);
          // The discard revision belongs to the draft, even after its files change.
          const floor = Math.max(discard || 0, record?.discarded ? revision : 0);
          const backup = values?.find(value => value.draft)?.draft;
          const savedBackup = draftRevision(backup) >= floor ? backup : null;
          const savedSession = draftRevision(session) >= floor ? session : null;
          const draft = draftRevision(savedBackup) > draftRevision(savedSession)
            ? savedBackup : savedSession || savedBackup || null;
          // The file transaction saves its own manifest even when the full draft cannot fit.
          const saved = revision >= floor && revision > draftRevision(draft)
            ? { ...(record.discarded ? null : draft), ...manifest } : draft;
          const sessionCleared = floor && clearSession?.(floor);
          if (discard && sessionCleared) void finishDiscard(key, discard);
          if (!discard && record?.discarded && !sessionCleared) {
            void change(key, () => forDraft(key, "readwrite", (store, id) => {
              const marker = store.get(discardId(id));
              marker.onsuccess = () => {
                if ((marker.result?.discardRevision || 0) < revision) {
                  try { store.put({ discardRevision: revision }, discardId(id)); }
                  catch { store.transaction.abort(); }
                }
              };
            }));
          }
          if (record && !saved?.draft_files_id) {
            if (draftRevision(saved) > revision || floor > revision) {
              void retryRemoval(key, record, null);
            } else if (record.cleanup || record.discarded && (discard || sessionCleared)) {
              const keepManifest = !record.discarded || !(discard || sessionCleared);
              void retryRemoval(key, record, keepManifest ? { manifest, discarded: record.discarded } : null);
            }
          }
          return saved || (floor && clearSession ? { file_count: 0, draft_files_revision: floor } : null);
        });
      }

      function finishDiscard(key, revision) {
        return change(key, () => forDraft(key, "readwrite", (store, id) => {
          const marker = store.get(discardId(id));
          marker.onsuccess = () => {
            if (marker.result?.discardRevision !== revision) return;
            const backup = store.get(metadataId(id));
            backup.onsuccess = () => {
              try {
                if (backup.result?.draft && draftRevision(backup.result.draft) < revision) store.delete(metadataId(id));
                store.delete(discardId(id));
              } catch { store.transaction.abort(); }
            };
          };
        }));
      }

      function writeMetadata(key, draft) {
        return boundedRead(change(key, async () => {
          await forDraft(key, "readwrite", (store, id) => draft
            ? store.put({ draft }, metadataId(id))
            : store.delete(metadataId(id)));
          return Boolean(claimedTab);
        }));
      }

      function change(key, operation) {
        // Keep the fallback write in order with later edits to this draft.
        const pending = (mutations.get(key) || Promise.resolve()).then(operation).catch(() => {});
        mutations.set(key, pending);
        return pending.then(result => {
          if (mutations.get(key) === pending) mutations.delete(key);
          return result;
        });
      }

      function removeFiles(store, id, record) {
        if (record) store.put(record, manifestId(id));
        else store.delete(manifestId(id));
        return store.delete(id);
      }

      function removeSettled(key, setId, draft) {
        return boundedRead(change(key, async () => {
          await forDraft(key, "readwrite", (store, id) => {
            const manifest = store.get(manifestId(id));
            const files = store.get(id);
            files.onsuccess = () => {
              // A replacement manifest can still use bytes from an older set.
              const record = manifest.result;
              const activeSet = record?.manifest?.draft_files_id || files.result?.setId;
              if (activeSet !== setId) return;
              try {
                if (draft?.draft_files_id && draft.draft_files_id !== setId && retainReplacement(store, id, files.result, draft)) return;
                // Keep a newer removal manifest and its file revision.
                const removal = record && !record.manifest.draft_files_id ?
                  { manifest: record.manifest, discarded: record.discarded } : null;
                removeFiles(store, id, removal);
              }
              catch { store.transaction.abort(); }
            };
          });
          return Boolean(claimedTab);
        }));
      }

      function retainReplacement(store, id, record, draft) {
        const { draft_files_id, draft_file_ids, draft_files_expiry, draft_files_revision,
          file_count, missing_files_id, missing_files_count } = draft;
        const expiresAt = draft_files_expiry || record?.expiresAt;
        if (!draft_file_ids?.length || !(expiresAt > Date.now())) return false;
        const retained = retainedRecord(record, draft_files_id, draft_file_ids, expiresAt);
        if (!retained) return false;

        // A failed replacement write can leave shared file IDs in the old snapshot.
        const manifest = { draft_files_id, draft_file_ids, draft_files_expiry: expiresAt, draft_files_revision,
          file_count, missing_files_id, missing_files_count };
        store.put({ manifest }, manifestId(id));
        store.put(retained, id);
        return true;
      }

      function retryRemoval(key, observed, replacement) {
        return change(key, () => forDraft(key, "readwrite", (store, id) => {
          const request = store.get(manifestId(id));
          request.onsuccess = () => {
            const current = request.result;
            if (current?.manifest?.draft_files_revision !== observed.manifest.draft_files_revision) return;
            try {
              if (observed.discarded) {
                const backup = store.get(metadataId(id));
                backup.onsuccess = () => {
                  const draft = backup.result?.draft;
                  if (draft && (draft.draft_files_revision || 0) < observed.manifest.draft_files_revision) {
                    try { store.delete(metadataId(id)); }
                    catch { store.transaction.abort(); }
                  }
                };
              }
              removeFiles(store, id, replacement);
            }
            catch { store.transaction.abort(); }
          };
        }));
      }

      function remove(key, manifest, { discarded = false, clearSession } = {}) {
        let cancelled = false;
        let transaction;
        const write = operation => forDraft(key, "readwrite", (store, id) => {
          if (cancelled) return store.transaction.abort();
          transaction = store.transaction;
          return operation(store, id);
        });
        const removal = change(key, async () => {
          if (cancelled) return false;
          try {
            const record = manifest && !discarded ? { manifest } : null;
            await write((store, id) => {
              if (discarded) {
                // Protect the session draft until the caller can clear it.
                store.put({ discardRevision: draftRevision(manifest) }, discardId(id));
                store.delete(metadataId(id));
              }
              return removeFiles(store, id, record);
            });
            return Boolean(claimedTab);
          } catch {
            // A failed delete must not make the old files eligible for restore.
            if (cancelled || !manifest) return false;
            await write((store, id) => {
              if (discarded) store.put({ discardRevision: draftRevision(manifest) }, discardId(id));
              return store.put({ manifest, discarded, cleanup: true }, manifestId(id));
            });
            return discarded && Boolean(claimedTab);
          }
        });
        if (!discarded) return removal;
        return boundedRead(removal).then(confirmed => {
          if (!confirmed) {
            // A queued delete must not run after the user can edit the draft again.
            cancelled = true;
            try { transaction?.abort(); } catch {}
            return false;
          }
          if (clearSession()) void finishDiscard(key, draftRevision(manifest));
          return true;
        });
      }

      function removeExpired(key, cutoff) {
        return change(key, () => forDraft(key, "readwrite", (store, id) => {
          const request = store.get(id);
          request.onsuccess = () => {
            if (request.result?.expiresAt <= cutoff) store.delete(id);
          };
        }));
      }

      function retainedRecord(record, setId, fileIds, expiresAt) {
        const retained = record?.expiresAt > Date.now() ? record.files
          .map((file, index) => ({ file, id: fileId(record, index) }))
          .filter(item => item.file instanceof File && fileIds.includes(item.id)) : [];
        if (!retained.length) return null;
        return { setId: setId || record.setId, files: retained.map(item => item.file),
          fileIds: retained.map(item => item.id), expiresAt };
      }

      function writeRetained(key, setId, fileIds, expiresAt, manifest) {
        return forDraft(key, "readwrite", (store, id) => {
          const request = store.get(id);
          request.onsuccess = () => {
            if (expiresAt <= Date.now()) return;
            const retained = retainedRecord(request.result, setId, fileIds, expiresAt);
            try {
              if (manifest) store.put({ manifest }, manifestId(id));
              if (retained) store.put(retained, id);
              else store.delete(id);
            } catch {
              store.transaction.abort();
            }
          };
        });
      }

      function save(key, files, manifest) {
        const { draft_files_id: setId, draft_file_ids: fileIds, draft_files_expiry: expiresAt } = manifest;
        // Start registration before a Send can take the record. Finish it before saving the files.
        const registration = boundedRead(tab().then(tabId => tabId &&
          saveUnsubmitted(key, tabId, setId, { expiresAt })));
        return change(key, async () => {
          await registration;
          return forDraft(key, "readwrite", (store, id) => {
            if (expiresAt <= Date.now()) return;
            store.put({ manifest }, manifestId(id));
            return store.put({ setId, files, fileIds, expiresAt }, id);
          }).catch(async () => {
            await writeRetained(key, setId, fileIds, expiresAt, manifest);
            return false;
          });
        });
      }

      function touch(key, setId, fileIds, expiresAt) {
        void tab().then(tabId => renewUnsubmitted(key, tabId, setId, expiresAt));
        return change(key, () => writeRetained(key, null, fileIds, expiresAt));
      }

      function renew(key, setId, fileIds, editedAt) {
        return boundedRead(change(key, async () => {
          let expiry;
          await forDraft(key, "readwrite", (store, id) => {
            const request = store.get(id);
            request.onsuccess = () => {
              const record = request.result;
              if (!Array.isArray(record?.files) || record.expiresAt <= editedAt) return;
              if (record.setId !== setId && !record.files.some((_, index) => fileIds?.includes(fileId(record, index)))) return;
              expiry = Math.max(record.expiresAt, editedAt + lifetime);
              store.put({ ...record, expiresAt: expiry }, id);
            };
          });
          return expiry;
        })).then(expiry => {
          void renewUnsubmitted(key, claimedTab, setId, expiry);
          return expiry;
        });
      }

      return { tab, currentTab: () => claimedTab, metadataKey, read, readMetadata, writeMetadata,
        save, touch, renew, remove, removeSettled, removeExpired, expires, isUnsubmitted, takeUnsubmitted, saveUnsubmitted };
    })();
  JS
end
