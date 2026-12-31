'use strict'

const variants = ['Tabs', 'Groups', 'Navigator'].map(layout => () => {
  const projects = ['Atlas', 'Beacon', 'Studio',
    ...Array.from({length: 57}, (_, i) => 'Project ' + String(i + 1).padStart(2, '0'))]
  const agents = ['Release notes', 'Build review', 'Search audit', 'Mobile layout',
    'API checks', 'Copy editor', 'Test runner'].map((name, id) => ({
    name, id, project: projects[id % 3], status: ['Running', 'Idle', 'Done'][id % 3]
  }))
  const selected = new Set()
  const closed = new Set()
  let directory = false
  let empty = false
  let scope = ''
  let filtered = []

  stage.innerHTML = `
    <h1>Agents</h1>
    <section id="navigation"></section>
    <header>
      <input type="search" id="query">
      <select id="order" aria-label="Sort">
        <option>Recent activity</option><option>Name</option>
      </select>
      <select id="filter" aria-label="Filter">
        <option>Active</option><option>Archived</option>
      </select>
    </header>
    <section id="count" aria-live="polite"></section>
    <footer hidden></footer>
    <div id="results"></div>
    <dialog></dialog>`
  const find = selector => stage.querySelector(selector)
  const query = find('#query')
  const order = find('#order')
  const filter = find('#filter')
  const dialog = find('dialog')
  const footer = find('footer')
  const results = find('#results')
  const button = (action, text, value = '', attrs = '') =>
    `<button data-action="${action}" data-value="${value}" ${attrs}>${text}</button>`
  const menu = (type, name, value) => button(type, '•••', value, `aria-label="Actions for ${name}"`)
  const matches = name => name.toLowerCase().includes(query.value.trim().toLowerCase())
  const members = project => agents.filter(a => a.project === project && !a.archived)

  function projectRow(project) {
    return `<article>${button('scope', project + ' · ' + members(project).length,
      project, `aria-pressed="${scope === project}"`)}
      ${menu('project', project, project)}</article>`
  }

  function agentRow(agent) {
    const {name, id, project, status} = agent
    const checked = selected.has(agent)
    return `<article>
      ${agent.archived ? '' : button('select', checked ? '✓' : '+', id,
        `aria-label="Select ${name}" aria-pressed="${checked}"`)}
      <div><b>${name}</b><small>${project} · ${id + 1} min ago</small></div>
      <strong>${agent.archived ? 'Archived' : status}</strong>
      ${menu('agent', name, id)}
    </article>`
  }

  function render() {
    const groups = layout === 'Groups'
    const searching = Boolean(query.value.trim())
    const split = layout === 'Navigator'
    const archived = filter.value === 'Archived'
    const list = agents.filter(a => Boolean(a.archived) === archived &&
      (!scope || a.project === scope) && (matches(a.name) || matches(a.project)))
    if (order.value === 'Name') list.sort((a, b) => a.name.localeCompare(b.name))
    const names = projects.filter(p => matches(p) || (!directory && list.some(a => a.project === p)))
    const shown = names.filter(p => !groups || empty || list.some(a => a.project === p))
    if (groups && order.value === 'Name') shown.sort()
    const search = directory ? 'projects' : scope || 'agents and projects'
    query.placeholder = 'Search ' + search
    query.setAttribute('aria-label', query.placeholder)
    filter.hidden = directory
    order.hidden = directory
    find('#navigation').innerHTML = layout === 'Tabs'
      ? button('tabs', 'Agents', '', `aria-pressed="${!directory}"`) +
        button('tabs', 'Projects', 'projects', `aria-pressed="${directory}"`)
      : groups ? button('empty', empty ? 'Hide empty projects' : 'Show empty projects')
      : button('navigate', 'Projects', '', 'class="phone"')
    if (scope) find('#navigation').innerHTML += button('scope', 'All agents') + menu('project', scope, scope)
    const rows = directory ? names.map(projectRow).join('') : list.map(agentRow).join('')
    results.className = split ? 'split' : ''
    if (groups) {
      results.innerHTML = shown.map(p => {
        const entries = list.filter(a => a.project === p)
        return `<details data-project="${p}" ${searching || !closed.has(p) ? 'open' : ''}>
          <summary>${p} · ${entries.length}</summary>${menu('project', p, p)}
          ${entries.map(agentRow).join('')}</details>`
      }).join('')
    } else {
      results.innerHTML = split
        ? `<aside>${button('scope', 'All agents')}${projects.map(projectRow).join('')}</aside>
           <div>${rows || 'No agents'}</div>` : rows
    }
    if (!results.innerHTML) results.textContent = 'No matches'
    filtered = directory ? [] : list
    find('#count').textContent = directory ? names.length + ' projects'
      : `${list.length} agents · ${search} · ${order.value}`
    footer.style.display = selected.size ? 'flex' : 'none'
    footer.innerHTML = `<b>${selected.size} selected</b>` + button('all', 'Select all visible') +
      button('clear', 'Deselect all') + button('archive', 'Archive') + button('clear', 'Done')
  }

  function modal(title, content) {
    dialog.innerHTML = `<h2>${title}</h2>${content}${button('cancel', 'Cancel')}`
    if (!dialog.open) dialog.showModal()
    dialog.querySelector('input, button').focus()
  }

  function resetView() {
    query.value = ''
    directory = false
    filter.value = 'Active'
    selected.clear()
  }

  stage.oninput = event => {
    if (event.target === query || event.target === order || event.target === filter) {
      if (event.target === filter) selected.clear()
      render()
    }
  }
  results.addEventListener('toggle', event => {
    const group = event.target
    if (!group.matches('details') || !group.isConnected || query.value.trim()) return
    if (group.open) closed.delete(group.dataset.project)
    else closed.add(group.dataset.project)
  }, true)

  stage.onclick = event => {
    event.target.closest('summary')?.focus()
    const target = event.target.closest('button')
    if (!target || !target.dataset.action) return
    const {action, value} = target.dataset
    const agent = agents[value]
    switch (action) {
      case 'tabs':
        resetView()
        scope = ''
        directory = Boolean(value)
        break
      case 'scope':
        resetView()
        scope = value
        break
      case 'empty':
        empty = !empty
        break
      case 'navigate':
        return modal('Projects', button('scope', 'All agents') + projects.map(projectRow).join(''))
      case 'project':
        return modal(value, button('create', 'New agent', value) + button('scope', 'Show agents', value))
      case 'create':
        return modal('New agent in ' + value, `<form data-project="${value}">
          <input required maxlength="60" aria-label="Agent name" placeholder="Agent name">
          <button class="primary">Create</button></form>`)
      case 'agent':
        return modal(agent.name, agent.archived ? button('restore', 'Restore', value)
          : button('select', 'Toggle selection', value) + button('archive', 'Archive', value))
      case 'restore':
        agent.archived = false
        break
      case 'select':
        if (selected.has(agent)) selected.delete(agent)
        else selected.add(agent)
        break
      case 'all':
        filtered.forEach(agent => {
          const group = find(`details[data-project="${agent.project}"]`)
          if (!group || group.open) selected.add(agent)
        })
        break
      case 'clear':
        selected.clear()
        break
      case 'archive': {
        const targets = agent ? [agent] : [...selected]
        dialog.targets = targets
        return modal('Archive ' + targets.length + ' agents?',
          targets.map(a => '<p>' + a.name + '</p>').join('') + button('confirm', 'Confirm archive'))
      }
      case 'confirm':
        dialog.targets.forEach(a => {
          a.archived = true
          selected.delete(a)
        })
        break
      case 'cancel':
        return dialog.close()
      default:
        return
    }
    dialog.close()
    render()
    const control = find(`[data-action="${action}"][data-value="${value}"]`)
    if (control?.getClientRects().length) control.focus()
    else query.focus()
  }
  stage.onsubmit = event => {
    event.preventDefault()
    const form = event.target
    const name = form.querySelector('input').value.trim()
    if (!name) return
    const project = form.dataset.project
    agents.unshift({name: name.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('"', '&quot;'),
      project, id: agents.length, status: 'Idle'})
    agents.forEach((a, id) => { a.id = id })
    resetView()
    scope = layout === 'Navigator' ? project : ''
    closed.delete(project)
    dialog.close()
    render()
  }
  render()
})
