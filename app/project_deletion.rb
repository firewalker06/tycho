# frozen_string_literal: true

require_relative "projects"
require_relative "project_routes"
require_relative "process_group"

class TnextProjectDeletion
  ROUTE = %r{\A/projects/([^/]+)/deletion/?\z}
  REQUEST = /\A[A-Za-z0-9_-]{1,100}\z/
  BUSY = %w[queued running].freeze
  PUBLIC_FIELDS = %w[project_key remove_data request_id phase status error created_at finished_at].freeze
  INTERRUPTED = "Deletion was interrupted. Check the project state, then retry."

  def initialize(catalog, runs, schedules, command)
    @catalog, @runs, @schedules, @command = catalog, runs, schedules, command
    @state = File.realpath(File.dirname(catalog))
    @jobs = File.join(@state, "project-deletions")
  end

  def dispatch(client, request, match)
    key = TnextProjectRoutes.decode(match[1])
    if request.method == "GET"
      job = status(key)
    else
      fields = TnextHost.read_json_body(client, request, 16_384)
      raise TnextHost::RequestError.new(400) unless fields.is_a?(Hash)

      job = start(key, fields)
    end
    TnextHost.write_json(client, request.method == "GET" ? 200 : 202, { "deletion" => job && job.slice(*PUBLIC_FIELDS) })
  rescue TnextProjects::RequestError => error
    TnextHost.write_json(client, error.status, { "error" => error.message })
  rescue IOError, SystemCallError
    TnextHost.write_json(client, 503, { "error" => "Could not read or save deletion progress. Try again." })
  end

  def status(key)
    state = TnextProjectCatalog.read_state(@catalog)
    job = state.dig("project_deletions", key)
    return nil unless job
    return nil if job["status"] == "completed" && project(state, key)
    return job unless BUSY.include?(job["status"])
    return job if job["status"] == "queued" && worker_alive?(job["worker_pid"])

    TnextAgentRunPlatform.lock(worker_path(key), File::LOCK_EX | File::LOCK_NB) do
      with_catalog do |current|
        latest = current.dig("project_deletions", key)
        next latest unless latest && latest["attempt"] == job["attempt"] && BUSY.include?(latest["status"])

        fail_job(current, latest, INTERRUPTED)
      end
    end || job
  end

  def start(key, fields)
    request_id = fields["request_id"]
    remove_data = fields.fetch("remove_data", false)
    conflict("Type the project key to confirm deletion") unless fields["confirmation"] == key
    conflict("remove_data must be true or false") unless remove_data == true || remove_data == false
    conflict("Deletion request ID is required") unless request_id.is_a?(String) && request_id.match?(REQUEST)

    status(key)
    with_catalog do |state|
      entry = project(state, key)
      jobs = state["project_deletions"] ||= {}
      job = jobs[key]
      if job && job["status"] == "completed" && entry && job["request_id"] != request_id
        job = nil
      end
      if job
        conflict("Another deletion request already exists. Check its progress.") if job["request_id"] != request_id
        conflict("Retry with the original deletion options") if job["remove_data"] != remove_data
        next job if job["status"] == "completed" || BUSY.include?(job["status"])
      else
        unless entry && !TnextProjectCatalog.hidden?(state, entry)
          raise TnextProjects::RequestError.new("Unknown project: #{key}", 404)
        end
      end
      conflicts = @schedules.project_schedule_keys(key)
      conflict("Remove schedules for this project before deletion: #{conflicts.join(', ')}") unless conflicts.empty?
      job ||= { "project_key" => key, "request_id" => request_id, "remove_data" => remove_data, "phase" => "archive",
                "fingerprint" => fingerprint(entry), "created_at" => Time.now.utc.iso8601,
                "agents" => @runs.project_deletion_agents(key),
                "prior_archives" => state.fetch("archived_projects", []).select { |archive| archive.dig("project", "key") == key }
                  .map { |archive| archive.fetch("request_id") } }
      verify_project!(entry, job)
      worker_path(key)
      job.merge!("status" => "queued", "error" => nil, "attempt" => SecureRandom.uuid, "worker_pid" => nil)
      jobs[key] = job
      TnextProjects.save_catalog(@catalog, state)
      begin
        command = @command + ["--project-deletion-worker", key, job.fetch("attempt")]
        pid = TnextProcessGroup.spawn(command, File::NULL, File::NULL)
        Process.detach(pid)
        job["worker_pid"] = pid
        TnextProjects.save_catalog(@catalog, state)
      rescue SystemCallError, IOError
        fail_job(state, job, "Could not start deletion. Retry with the same options.")
      end
      job
    end
  end

  def work(key, attempt)
    TnextAgentRunPlatform.lock(worker_path(key), File::LOCK_EX | File::LOCK_NB) do
      claimed = with_catalog do |state|
        job = state.dig("project_deletions", key)
        next unless job && job["attempt"] == attempt && job["status"] == "queued"

        job["status"] = "running"
        TnextProjects.save_catalog(@catalog, state)
        [job, state.fetch("projects").map { |entry| entry.fetch("path") }]
      end
      perform(*claimed) if claimed
    end
  end

  private

  def perform(job, workspaces)
    key = job.fetch("project_key")
    data = TnextProjectDeletionData.new(@state, @jobs, key, job, workspaces)
    change_job(job) { |state, _| verify_project!(project(state, key), job) }
    if job["phase"] == "archive"
      job.fetch("agents").each { |agent| @runs.archive_schedule_agent(agent, key) }
      data.archive_logs
      change_job(job) { |_, current| current["phase"] = "archived" }
    end
    if job["remove_data"]
      job.fetch("agents").each { |agent| @runs.purge_project_agent(key, agent) { |path| data.remove(path) } }
      data.purge_logs
    end
    change_job(job) do |state, current|
      entry = project(state, key)
      verify_project!(entry, job)
      state.fetch("projects").delete(entry)
      seeded = state.fetch("agents", []).select { |agent| agent["project_key"] == key }
      state.fetch("agents", []).reject! { |agent| agent["project_key"] == key }
      archives = state["archived_projects"] ||= []
      if job["remove_data"]
        archives.select { |archive| archive.dig("project", "key") == key }.each do |archive|
          archive.delete("seeded_agents")
          archive.delete("agent_keys")
        end
      end
      archived = { "project" => entry, "request_id" => job["request_id"] }
      archived.merge!("seeded_agents" => seeded, "agent_keys" => job["agents"]) unless job["remove_data"]
      archives << archived
      %w[agents prior_archives worker_pid attempt fingerprint].each { |field| current.delete(field) }
      current.merge!("status" => "completed", "error" => nil, "finished_at" => Time.now.utc.iso8601)
    end
  rescue TnextProjects::RequestError, TnextAgentRuns::RequestError => error
    change_job(job) { |_, current| current.merge!("status" => "failed", "error" => error.message) }
  rescue StandardError
    change_job(job) do |_, current|
      current.merge!("status" => "failed", "error" => "Deletion failed. Some work may be complete. Retry with the same options.")
    end
  end

  def change_job(job)
    with_catalog do |state|
      current = state.dig("project_deletions", job.fetch("project_key"))
      raise IOError unless current && current["attempt"] == job["attempt"] && current["status"] == "running"

      yield state, current
      TnextProjects.save_catalog(@catalog, state)
    end
  end

  def fail_job(state, job, message)
    job.merge!("status" => "failed", "error" => message)
    TnextProjects.save_catalog(@catalog, state)
    job
  end

  def project(state, key)
    state.fetch("projects").find { |entry| entry.fetch("key") == key }
  end

  def fingerprint(entry)
    Digest::SHA256.hexdigest(JSON.generate(entry.sort.to_h))
  end

  def verify_project!(entry, job)
    unless entry && fingerprint(entry) == job["fingerprint"]
      conflict("Project configuration changed. Deletion is blocked.")
    end
  end

  def with_catalog
    TnextProjectCatalog.transaction(@catalog) { yield TnextProjectCatalog.read_state(@catalog) }
  end

  def worker_path(key)
    Dir.mkdir(@jobs, 0o700) unless File.directory?(@jobs)
    raise IOError if File.symlink?(@jobs)

    File.join(@jobs, Digest::SHA256.hexdigest(key) + ".lock")
  end

  def worker_alive?(pid)
    return false unless pid.is_a?(Integer) && pid.positive?

    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  def conflict(message)
    raise TnextProjects::RequestError.new(message, 409)
  end
end

class TnextProjectDeletionData
  def initialize(state, jobs, key, job, workspaces)
    @state = state
    @workspaces = workspaces.map { |path| File.realpath(path) rescue File.expand_path(path) }
    return unless key.match?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/) && key != "archived"

    @logs = File.join(state, "logs", "projects", key)
    @archives = ([job.fetch("request_id")] + job.fetch("prior_archives", [])).uniq.map do |id|
      File.join(jobs, Digest::SHA256.hexdigest(JSON.generate([key, id])) + ".logs")
    end
  end

  def archive_logs
    return unless @logs

    source = checked(@logs)
    return unless File.exist?(source)

    destination = checked(@archives.first)
    raise IOError unless File.directory?(source) && !File.exist?(destination)

    File.rename(source, destination)
  end

  def purge_logs
    @archives&.each { |path| remove(path) }
  end

  def remove(path)
    prune(checked(path))
  end

  private

  def checked(path)
    path = File.expand_path(path)
    raise IOError unless path.start_with?("#{@state}/")

    if @workspaces.any? { |workspace| path == workspace || path.start_with?("#{workspace}/") || workspace.start_with?("#{path}/") }
      raise IOError
    end
    ancestor = path
    until ancestor == @state
      raise IOError if File.symlink?(ancestor)

      ancestor = File.dirname(ancestor)
    end
    path
  end

  def prune(path)
    if File.symlink?(path) || File.file?(path)
      File.unlink(path)
    elsif File.directory?(path)
      Dir.children(path).each { |entry| prune(File.join(path, entry)) }
      Dir.rmdir(path)
    elsif File.exist?(path)
      File.unlink(path)
    end
  end
end
