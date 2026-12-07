function taigaPageSelect(request) {
  if (!(this instanceof HTMLSelectElement) || !this.isConnected || this.matches(':disabled')) {
    return {status: 'unavailable'};
  }

  function enabled(option) {
    const group = option.closest('optgroup');
    return !option.matches(':disabled,[hidden]') && !group?.hidden &&
      getComputedStyle(option).display !== 'none' && (!group || getComputedStyle(group).display !== 'none');
  }

  // A review belongs to this control in the current document. The option
  // values stay in the inspector world, including when labels are identical.
  const plans = globalThis.__taigaSelectPlans ??= new WeakMap();
  let plan = plans.get(this);
  if (request.operation === 'options' && !request.optionSnapshot) {
    plan = {id: request.nextID, snapshot: request.snapshot,
      multiple: this.multiple, options: new Map(), serial: 0};
    plans.set(this, plan);
  } else if (!plan || plan.id !== request.optionSnapshot || plan.snapshot !== request.snapshot ||
             plan.multiple !== this.multiple) {
    return {status: 'stale'};
  }

  if (request.operation === 'options') {
    const rows = [];
    const end = Math.min(this.options.length, request.offset + 160);
    for (let index = request.offset; index < end; ++index) {
      const option = this.options[index];
      let saved = plan.options.get(index);
      if (!saved || saved.node.deref() !== option || saved.label !== option.label || saved.value !== option.value) {
        saved = {ref: `o${index}.${++plan.serial}`, node: new WeakRef(option), label: option.label, value: option.value};
        plan.options.set(index, saved);
      }
      rows.push({ref: saved.ref, label: saved.label.slice(0, 180).toWellFormed(),
        enabled: enabled(option), selected: option.selected});
    }
    return {status: 'ok', optionSnapshot: plan.id, multiple: plan.multiple, options: rows,
      nextOffset: end < this.options.length ? end : null};
  }

  if (!this.multiple && request.choices.length !== 1) return {status: 'cardinality'};
  const desired = new Set();
  for (const ref of request.choices) {
    const match = /^o(\d+)\.\d+$/.exec(ref);
    if (!match) return {status: 'stale'};
    const index = Number(match[1]), saved = plan.options.get(index), option = this.options[index];
    if (!option || !saved || saved.ref !== ref || saved.node.deref() !== option ||
        saved.label !== option.label || saved.value !== option.value) return {status: 'stale'};
    if (!enabled(option)) return {status: 'disabled'};
    desired.add(option);
  }

  const confirmed = () => this.isConnected && this.selectedOptions.length === desired.size &&
    Array.from(this.selectedOptions).every(option => desired.has(option));
  const changed = !confirmed();
  if (changed) {
    if (this.multiple) {
      this.selectedIndex = -1;
      for (const option of desired) option.selected = true;
    } else {
      this.selectedIndex = desired.values().next().value.index;
    }
    this.dispatchEvent(new Event('input', {bubbles: true, composed: true}));
    this.dispatchEvent(new Event('change', {bubbles: true}));
  }
  return {status: 'ok', changed, selectionConfirmed: confirmed()};
}
