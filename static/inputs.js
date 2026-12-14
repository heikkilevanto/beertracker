// inputs.js

// Compute a short name from a location/brew name.
// Mirrors beerboard::compute_short_location_name in beerboard.pm.
// Returns the shortened string, or null if no shortening applies.
function computeShortName(name) {
  if (!name) return null;
  var short = name;
  short = short.replace(/\b(the|brouwerij|brasserie|van|den|Bräu|Brauerei)\b/gi, '');
  short = short.replace(/.*(Schneider).*/i, '$1');
  short = short.replace(/ &amp; /g, '&amp;');
  short = short.replace(/ & /g, '&');
  short = short.replace(/^ +/, '');
  short = short.replace(/[ -].*$/, '');
  if (short === name) return null;
  return short;
}

// Dropdown with filtering and (new)

// Set a dropdown's value (hidden input) and its visible filter display in one step.
// Works for both plain text inputs and dropdown hidden inputs.
// Dispatches an 'input' event on the hidden input so propagation listeners fire.
function setDropdownValue(inp, val) {
  if (!inp) return;
  inp.value = val;
  const filterDisp = inp.closest?.('.dropdown-main')?.querySelector('.dropdown-filter');
  if (filterDisp) { filterDisp.value = val; filterDisp.oldvalue = val; }
  inp.dispatchEvent(new Event('input'));
}

// Tags chip input widget (issue 624)
function initTagsInput(container, fieldname) {
  if (!container) return;
  const currentDiv  = container.querySelector('.tags-current');
  const availableDiv = container.querySelector('.tags-available');
  const hiddenInput = container.querySelector("input[type=hidden][name=" + fieldname + "]");
  const newBtn      = container.querySelector('.tag-new-btn');
  const newField    = container.querySelector('.tags-new-field');
  const newInput    = container.querySelector('.tags-new-input');
  const addBtn      = container.querySelector('.tags-add-btn');

  // Delegated remove-chip handler — covers pre-rendered and dynamically added chips
  currentDiv.addEventListener('click', (e) => {
    const removeLink = e.target.closest('.chip-remove');
    if (!removeLink) return;
    e.preventDefault();
    const wrapper = removeLink.closest('.chip-wrapper');
    const tag = wrapper.querySelector('.chip-label').textContent.trim();
    wrapper.remove();
    refreshBreaks(currentDiv, '.chip-wrapper', 5);
    // Re-enable corresponding available chip
    if (availableDiv) {
      const avChip = availableDiv.querySelector(`.tag-available-chip[data-tag="${tag}"]`);
      if (avChip) avChip.classList.remove('used');
    }
  });

  // Click on an available chip → add to current chips
  if (availableDiv) {
    availableDiv.addEventListener('click', (e) => {
      const chip = e.target.closest('.tag-available-chip');
      if (!chip || chip.classList.contains('tag-new-btn') || chip.classList.contains('used')) return;
      const tag = chip.getAttribute('data-tag');
      addCurrentChip(tag);
      chip.classList.add('used');
    });
  }

  // (New tag) chip → reveal text input
  if (newBtn && newField) {
    newBtn.addEventListener('click', () => {
      newField.hidden = false;
      if (newInput) newInput.focus();
    });
  }

  // Commit a new tag from the free-text input
  function commitNewTag() {
    if (!newInput) return;
    const tag = newInput.value.trim().replace(/^#+/, '').toLowerCase();
    if (!tag) return;
    const existing = Array.from(currentDiv.querySelectorAll('.chip-label'))
      .map(el => el.textContent.trim().toLowerCase());
    if (!existing.includes(tag)) {
      addCurrentChip(tag);
      // Grey out in available if it happens to exist there
      if (availableDiv) {
        const avChip = availableDiv.querySelector(`.tag-available-chip[data-tag="${tag}"]`);
        if (avChip) avChip.classList.add('used');
      }
    }
    newInput.value = '';
    if (newField) newField.hidden = true;
  }

  if (addBtn) addBtn.addEventListener('click', commitNewTag);
  if (newInput) {
    newInput.addEventListener('keydown', (e) => {
      if (e.key === 'Enter')  { e.preventDefault(); commitNewTag(); }
      if (e.key === 'Escape') { if (newField) newField.hidden = true; newInput.value = ''; }
    });
  }

  // Pre-submit: collect chip labels and write to the hidden Tags input
  const form = container.closest('form');
  if (form && hiddenInput) {
    form.addEventListener('submit', () => {
      const labels = Array.from(currentDiv.querySelectorAll('.chip-label'))
        .map(el => el.textContent.trim())
        .filter(t => t);
      hiddenInput.value = labels.join(' ');
    }, true); // capture phase
  }

  // Helper: create and append a current-tag chip
  function addCurrentChip(tag) {
    const wrapper = document.createElement('span');
    wrapper.className = 'chip-wrapper';
    const chip = document.createElement('span');
    chip.className = 'dropdown-chip';
    const label = document.createElement('span');
    label.className = 'chip-label';
    label.textContent = tag;
    const removeLink = document.createElement('a');
    removeLink.className = 'chip-remove';
    removeLink.href = '#';
    removeLink.textContent = '\u00d7';
    chip.appendChild(label);
    chip.appendChild(removeLink);
    wrapper.appendChild(chip);
    currentDiv.appendChild(wrapper);
    refreshBreaks(currentDiv, '.chip-wrapper', 5);
  }

  // Helper: remove all .tag-line-break elements and re-insert after every nth chip
  function refreshBreaks(div, selector, n) {
    div.querySelectorAll('.tag-line-break').forEach(el => el.remove());
    const items = Array.from(div.querySelectorAll(selector));
    items.forEach((item, i) => {
      if ((i + 1) % n === 0) {
        const br = document.createElement('span');
        br.className = 'tag-line-break';
        item.after(br);
      }
    });
  }
} // initTagsInput

function initDropdown(container) {
  const filterInput   = container.querySelector(".dropdown-filter");
  const hiddenInput   = container.querySelector(".dropdown-main input[type=hidden]");
  const dropdownList  = container.querySelector(".dropdown-list");
  const newDiv        = container.querySelector(".dropdown-new");
  const isMulti       = container.getAttribute('data-multi') === '1';
  const chipsDiv      = container.querySelector('.dropdown-chips');

  // Store original maxHeight to restore later
  const originalMaxHeight = dropdownList.style.maxHeight || '';

  // Simplenew: on blur of the simple text input, copy value to hidden+filter and restore view
  if (newDiv && newDiv.getAttribute('data-simplenew') === '1') {
    const simpleInput = newDiv.querySelector('input[type=text]');
    if (simpleInput) {
      simpleInput.addEventListener('blur', () => {
        const val = simpleInput.value.trim();
        setDropdownValue(hiddenInput, val);
        newDiv.hidden = true;
        container.querySelector('.dropdown-main').hidden = false;
      });
    }
  }

  // Delegated removal handler covers both pre-rendered and dynamically added chips
  if (chipsDiv) {
    chipsDiv.addEventListener('click', (e) => {
      const removeBtn = e.target.closest('.chip-remove');
      if (removeBtn) {
        e.preventDefault();
        removeBtn.closest('.chip-wrapper').remove();
      }
    });
  }

  // Select item
  dropdownList.addEventListener("click", (event) => {
    const item = event.target.closest('.dropdown-item');
    if (!item) return;

    // Check if clicking on an action link (scan/new).
    // Only act if the user clicked directly on a .action-link span, not on padding.
    const actionLink = event.target.closest('.action-link');
    if (actionLink) {
      const action = actionLink.getAttribute('data-action');
      if (action === 'scan') {
        // Start barcode scanning
        scanBarcodeForDropdown(container, filterInput, hiddenInput, dropdownList);
        return;
      } else if (action === 'new') {
        // Show new form
        filterInput.value = '(new)';
        filterInput.oldvalue = "";
        hiddenInput.value = 'new';
        hiddenInput.dispatchEvent(new Event('input'));
        dropdownList.style.display = "none";
        container.querySelector(".dropdown-main").hidden = true;
        if (newDiv) {
          newDiv.hidden = false;
          const inputs = newDiv.querySelectorAll('[data-required="1"]');
          inputs.forEach(inp => {
            if (inp.offsetParent != null) inp.setAttribute("required", "required");
            else inp.removeAttribute("required");
          });
          newDiv.querySelector("input")?.focus();
          // Prefill the new-brew Barcode field from the glass barcode, if any
          const glassBc = document.getElementById('barcode');
          if (glassBc && glassBc.value) {
            const newBc = newDiv.querySelector('[name$="Barcode"]');
            if (newBc) newBc.value = glassBc.value;
          }
          // Propagate Country/Region typed in the new-producer sub-form up to the brew fields
          if (hiddenInput.name.match(/ProducerLocation$/i)) {
            const fieldPrefix   = hiddenInput.name.replace(/ProducerLocation$/i, '');
            const newCountryInp = newDiv.querySelector("[name$='Country']");
            const newRegionInp  = newDiv.querySelector("[name$='Region']");
            const targetCountry = document.querySelector("[name='" + fieldPrefix + "Country']");
            const targetRegion  = document.querySelector("[name='" + fieldPrefix + "Region']");
            if (newCountryInp && targetCountry) {
              const propagateCountry = () => { setDropdownValue(targetCountry, newCountryInp.value); };
              newCountryInp.addEventListener('input', propagateCountry);
              newCountryInp.addEventListener('blur',  propagateCountry);
            }
            if (newRegionInp && targetRegion) {
              newRegionInp.addEventListener('input', () => { setDropdownValue(targetRegion, newRegionInp.value); });
            }
          }
          // Auto-fill related person sub-form from parent person fields
          if (hiddenInput.name.match(/RelatedPerson$/i)) {
            const form = hiddenInput.closest('form');
            if (form) {
              ['Description', 'Contact'].forEach(fieldName => {
                const parentInp = form.querySelector('[name="' + fieldName + '"]');
                const newInp = newDiv.querySelector('[name="newperson' + fieldName + '"]');
                if (parentInp && newInp && parentInp.value && !newInp.value) {
                  newInp.value = parentInp.value;
                }
              });
            }
          }
        }
        return;
      } else if (action === 'clr') {
        setDropdownValue(hiddenInput, '');
        container.classList.remove('open');
        filterInput.blur();
        return;
      }
    }

    // Don't treat the actions row as a selectable item
    if (item.id === 'actions') return;

    // Regular item selection
    if (isMulti && chipsDiv) {
      addChip(chipsDiv, hiddenInput, item);
      filterInput.value = '';
      filterInput.oldvalue = '';
      filterItems(filterInput, dropdownList);
    } else {
      applyItemSelection(item, filterInput, hiddenInput, dropdownList);
      // A manually picked brew keeps any barcode the user already entered
      // (e.g. scanned earlier) so it can be attached via Upd Br. Only the
      // Upd Br checkbox is reset. Re-enable the barcode input in case a
      // previous scan had disabled it (a matched brew's own code).
      if (hiddenInput.name === 'Brew') {
        const barcodeInput = document.getElementById('barcode');
        if (barcodeInput) { barcodeInput.disabled = false; }
        const checkbox = document.getElementById('setbrewcode');
        if (checkbox) { checkbox.checked = false; checkbox.disabled = false; }
        updateBarcodeMarker();
      }
    }
  });

  // Focus
  filterInput.addEventListener("focus", () => {
    dropdownList.style.display = "block";
    filterInput.oldvalue = filterInput.value;
    filterInput.value = "";
    filterItems(filterInput, dropdownList);
    // Scroll so first real item is at top, hiding actions row above
    const actionsItem = dropdownList.querySelector('#actions');
    if (actionsItem) {
      // Only force shorter height if dropdown wouldn't normally scroll
      const defaultMaxHeight = 300; // matches CSS
      if (dropdownList.scrollHeight <= defaultMaxHeight) {
        const itemHeight = actionsItem.nextElementSibling?.offsetHeight || 25;
        dropdownList.style.maxHeight = (actionsItem.offsetHeight + itemHeight * 3) + 'px';
      }
      dropdownList.scrollTop = actionsItem.offsetHeight;
    }
  });

  // Blur
  filterInput.addEventListener("blur", () => {
    if (filterInput.oldvalue) filterInput.value = filterInput.oldvalue;
    setTimeout(() => {
      dropdownList.style.display = "none";
      // Restore original maxHeight
      if (originalMaxHeight) {
        dropdownList.style.maxHeight = originalMaxHeight;
      } else {
        dropdownList.style.maxHeight = '';
      }
    }, 200);
  });

  // Typing
  filterInput.addEventListener("input", () => {
    filterItems(filterInput, dropdownList);
  });

  // Escape
  filterInput.addEventListener("keydown", (event) => {
    if (event.key === "Escape" || event.keyCode === 27) filterInput.blur();
  });
}

  // Scan barcode and resolve it from the embedded barcode map.
  // The scanned code is always written to the form's barcode input, so it is
  // recorded even when no brew/glass matches (user picks the brew manually).
  function scanBarcodeForDropdown(container, filterInput, hiddenInput, dropdownList) {
    const tempInput = document.createElement('input');
    tempInput.type = 'hidden';
    tempInput.id = 'temp-barcode-scan-' + Date.now();
    document.body.appendChild(tempInput);

    let cleanedUp = false;

    function onScanned() {
      if (cleanedUp) return;
      cleanedUp = true;
      clearTimeout(safetyTimer);
      tempInput.removeEventListener('input', onScanned);
      const scannedCode = tempInput.value;
      tempInput.remove();
      resolveScannedBarcode(scannedCode, filterInput, hiddenInput, dropdownList);
    }

    tempInput.addEventListener('input', onScanned);

    const safetyTimer = setTimeout(() => {
      if (!cleanedUp) {
        cleanedUp = true;
        tempInput.removeEventListener('input', onScanned);
        tempInput.remove();
      }
    }, 30000);

    startBarcodeScanning(tempInput.id);
  }

  // Look a scanned code up in the embedded #barcode-map JSON, select the brew,
  // pre-fill vol/price/alc, and set the override-checkbox/barcode state.
  function resolveScannedBarcode(code, filterInput, hiddenInput, dropdownList) {
    const barcodeInput = document.getElementById('barcode');
    const checkbox = document.getElementById('setbrewcode');
    const barcodeline = document.getElementById('barcodeline');
    if (barcodeInput) barcodeInput.value = code;   // store even on a no-match
    if (barcodeline) barcodeline.hidden = false;   // let the user see the state

    let entry = null;
    const mapEl = document.getElementById('barcode-map');
    if (mapEl) {
      try {
        entry = JSON.parse(mapEl.textContent)[code] || null;
      } catch (e) {
        entry = null;
      }
    }

    if (!entry) {
      // Not found: keep the code in the input; user picks the brew manually.
      if (checkbox) { checkbox.checked = false; checkbox.disabled = false; }
      if (barcodeInput) barcodeInput.disabled = false;
      filterInput.value = 'No glass or brew found with barcode ' + code;
      setTimeout(() => {
        filterInput.value = '';
        filterInput.focus();
      }, 2000);
      return;
    }

    // Found: locate the brew item and apply its defaults + brewtype sync,
    // then override vol/pr/alc with this entry's values.
    const items = Array.from(dropdownList.children);
    const item = items.find(el => el.id && el.id === String(entry.brew));
    if (item && hiddenInput) {
      applyItemSelection(item, filterInput, hiddenInput, dropdownList);
    }
    const volinp = document.getElementById('vol');
    const prinp = document.getElementById('pr');
    const alcinp = document.getElementById('alc');
    if (volinp) volinp.value = (entry.vol != null && entry.vol !== '') ? entry.vol + 'c' : '';
    if (prinp) prinp.value = (entry.price != null && entry.price !== '') ? entry.price + '.-' : '';
    if (alcinp) alcinp.value = (entry.alc != null && entry.alc !== '') ? entry.alc + '%' : '';

    // Override-checkbox + barcode-input state, driven by the entry's def:
    //   def == ""      -> brew has no default code -> pre-check the override.
    //   def != code    -> brew has a different code -> unchecked, opt-in.
    //   def == code    -> already the brew's code -> nothing to update.
    const def = entry.def || '';
    if (checkbox) {
      if (def === '') {
        checkbox.checked = true;
        checkbox.disabled = false;
      } else {
        checkbox.checked = false;
        checkbox.disabled = (def === code);
      }
    }
    if (barcodeInput) {
      // Disable only when the code already is the brew's default: not
      // submitting it then loses nothing (postglass keeps the stored value).
      barcodeInput.disabled = (def === code);
    }
    updateBarcodeMarker();
  }

  // Build a brew-id -> default barcode map from the embedded #barcode-map JSON.
  // A brew's own code is the entry whose def equals its key (code).
  function getBrewDefaultMap() {
    const out = {};
    const mapEl = document.getElementById('barcode-map');
    if (!mapEl) return out;
    try {
      const map = JSON.parse(mapEl.textContent);
      for (const code in map) {
        const e = map[code];
        if (e && e.def && e.def === code && e.brew) {
          out[e.brew] = code;
        }
      }
    } catch (err) { /* ignore malformed map */ }
    return out;
  }

  // Show a small marker in its own row under the barcode field when the
  // selected brew already has a (different) default code than the one
  // entered/scanned. Hidden when the brew has no code, no brew is selected,
  // or the entered code matches it.
  function updateBarcodeMarker() {
    const marker = document.getElementById('barcode-marker');
    const markerRow = document.getElementById('barcode-marker-row');
    const barcodeInput = document.getElementById('barcode');
    const brewHidden = document.getElementById('Brew');
    if (!marker || !barcodeInput || !brewHidden) return;
    const brewId = brewHidden.value;
    const entered = (barcodeInput.value || '').trim();
    if (!brewId || brewId === 'new' || !entered) {
      marker.hidden = true;
      if (markerRow) markerRow.hidden = true;
      return;
    }
    const brewDefaults = getBrewDefaultMap();
    const brewCode = brewDefaults[brewId];
    if (brewCode && brewCode !== entered) {
      marker.textContent = 'Current code: ' + brewCode;
      marker.hidden = false;
      if (markerRow) markerRow.hidden = false;
    } else {
      marker.hidden = true;
      if (markerRow) markerRow.hidden = true;
    }
  }

// Add a chip to the chips container for a given dropdown item (deduplicates by id)
function addChip(chipsDiv, hiddenInput, item) {
  const already = Array.from(chipsDiv.querySelectorAll('input[type=hidden]'))
    .some(h => h.value === item.id);
  if (already) return;
  const wrapper = document.createElement('span');
  wrapper.className = 'chip-wrapper';
  const chip = document.createElement('span');
  chip.className = 'dropdown-chip';
  chip.textContent = item.textContent.trim() + ' ';
  const removeBtn = document.createElement('a');
  removeBtn.className = 'chip-remove';
  removeBtn.href = '#';
  removeBtn.textContent = '\u00d7';
  removeBtn.addEventListener('click', (e) => { e.preventDefault(); wrapper.remove(); });
  chip.appendChild(removeBtn);
  const chipHidden = document.createElement('input');
  chipHidden.type = 'hidden';
  chipHidden.name = hiddenInput.name + '_id';
  chipHidden.value = item.id;
  wrapper.appendChild(chip);
  wrapper.appendChild(chipHidden);
  chipsDiv.appendChild(wrapper);
} // addChip

// Apply the side-effects of selecting a dropdown item (used by click and barcode scan)
function applyItemSelection(item, filterInput, hiddenInput, dropdownList) {
  filterInput.value = item.textContent;
  filterInput.oldvalue = "";
  hiddenInput.value = item.id;
  hiddenInput.dispatchEvent(new Event('input'));
  dropdownList.style.display = "none";

  // update alc if present
  const alcinp = document.getElementById("alc");
  const selalc = item.getAttribute("alc");
  if (alcinp && selalc) alcinp.value = selalc + "%";

  // update pr if present
  const prinp = document.getElementById("pr");
  const selpr = item.getAttribute("defprice");
  if (prinp && selpr && selpr.trim()) prinp.value = selpr + ".-";

  // update vol if present
  const volinp = document.getElementById("vol");
  const selvol = item.getAttribute("defvol");
  if (volinp && selvol && selvol.trim()) volinp.value = selvol + "c";

  // update Country and Region from producer (only for ProducerLocation dropdowns)
  if (hiddenInput.name.match(/ProducerLocation$/i)) {
    const fieldPrefix = hiddenInput.name.replace(/ProducerLocation$/i, '');
    const countryinp = document.querySelector("[name='" + fieldPrefix + "Country']");
    const selcountry = item.getAttribute("country");
    if (countryinp && selcountry && !countryinp.value.trim()) setDropdownValue(countryinp, selcountry);
    const regioninp = document.querySelector("[name='" + fieldPrefix + "Region']");
    const selregion = item.getAttribute("region");
    if (regioninp && selregion && !regioninp.value.trim()) setDropdownValue(regioninp, selregion);
  }

  // update main brew type when a brew is selected
  if (hiddenInput.name === 'Brew') {
    const mainType = document.getElementById('selbrewtype');
    const itemType = item.getAttribute('brewtype');
    if (mainType && itemType && mainType.value !== itemType) {
      setDropdownValue(mainType, itemType);
    }
  }

  // update subtype if Restaurant brewtype
  const selbrewtype = document.getElementById("selbrewtype");
  const selbrewsubtype = document.getElementById("selbrewsubtype");
  const locsubtype = item.getAttribute("locsubtype");
  if (selbrewtype && selbrewsubtype && locsubtype && selbrewtype.value === "Restaurant") {
    setDropdownValue(selbrewsubtype, locsubtype);
  }

  // show note if generic brew
  if (item.textContent.includes("(Gen)")) {
    const noteline = document.getElementById("noteline");
    if (noteline) noteline.hidden = false;
    const toggle = document.getElementById("notetag");
    if (toggle) toggle.hidden = true;
  }

  // An existing item was picked: re-hide the nested new-form and undo the
  // required-promotion, or its empty required fields would block submission
  const dropdownContainer = hiddenInput.closest('.dropdown');
  const newDiv = dropdownContainer ? dropdownContainer.querySelector('.dropdown-new') : null;
  if (newDiv) {
    newDiv.hidden = true;
    newDiv.querySelectorAll('[data-required="1"]').forEach(inp => {
      inp.removeAttribute('required');
    });
  }
} // applyItemSelection

// Get or create the tag-suggestion row (prepended to the top of the list)
function getOrCreateTagRow(dropdownList) {
  let tagRow = dropdownList.querySelector('.dropdown-tag-row');
  if (!tagRow) {
    tagRow = document.createElement('div');
    tagRow.className = 'dropdown-tag-row';
    tagRow.id = 'tag-row';
    dropdownList.prepend(tagRow);
  }
  return tagRow;
} // getOrCreateTagRow

// Render tag chips and optional "All of #tag" link into tagRow.
// tagSearch is the lowercased text after '#' (empty string means show all items with any tag).
// A trailing space in tagSearch means exact (case-insensitive) match instead of prefix match.
// selbrewtype is optional: if set, only items whose brewtype matches contribute their tags.
function renderTagRow(tagRow, tagSearch, dropdownList, filterInput, selbrewtype) {
  const container = dropdownList.closest('.dropdown');
  const isMulti   = container && container.getAttribute('data-multi') === '1';
  const chipsDiv  = container && container.querySelector('.dropdown-chips');
  const hiddenInput = container && container.querySelector('.dropdown-main input[type=hidden]');

  // Trailing space triggers exact match; otherwise prefix match
  const isExact = tagSearch.endsWith(' ');
  const searchKey = isExact ? tagSearch.trimEnd() : tagSearch;

  // Collect unique matching tags from visible items, in list (recency) order, cap at 8
  const seenTags = new Set();
  const matchingTags = [];
  Array.from(dropdownList.querySelectorAll('.dropdown-item')).forEach(item => {
    if (item.id === 'tag-row' || item.id === 'actions') return;
    if (selbrewtype && selbrewtype.value) {
      const brewtype = item.getAttribute('brewtype');
      if (brewtype && brewtype !== selbrewtype.value) return;
    }
    const rawTags = (item.getAttribute('tags') || '').trim();
    if (!rawTags) return;
    rawTags.split(/\s+/).forEach(tag => {
      if (!tag) return;
      const tagLower = tag.toLowerCase();
      if (seenTags.has(tagLower)) return;
      if (searchKey === '' || (isExact ? tagLower === searchKey : tagLower.startsWith(searchKey))) {
        seenTags.add(tagLower);
        matchingTags.push(tag);
      }
    });
  });

  tagRow.innerHTML = '';

  // Show "no tags" message when search is non-empty but nothing matches
  if (matchingTags.length === 0 && searchKey !== '') {
    const msg = document.createElement('span');
    msg.className = 'tag-no-match';
    msg.textContent = 'no tags like #' + searchKey;
    tagRow.appendChild(msg);
    return;
  }

  matchingTags.slice(0, 8).forEach(tag => {
    const chip = document.createElement('span');
    chip.className = 'tag-suggestion';
    chip.textContent = '#' + tag;
    chip.addEventListener('mousedown', e => e.preventDefault());
    chip.addEventListener('click', e => {
      e.stopPropagation();
      // Trailing space triggers exact match on this specific tag
      filterInput.value = '#' + tag.toLowerCase() + ' ';
      filterItems(filterInput, dropdownList);
      filterInput.focus();
    });
    tagRow.appendChild(chip);
  });

  // "All of #tag" link — only when exactly one tag matches
  if (matchingTags.length === 1) {
    const tag = matchingTags[0];
    const link = document.createElement('a');
    link.className = 'tag-select-all';
    link.href = '#';
    link.textContent = 'All of #' + tag;
    link.addEventListener('mousedown', e => e.preventDefault());
    link.addEventListener('click', e => {
      e.preventDefault();
      // Use exact match (trailing space) to avoid selecting items from similarly-named tags
      filterInput.value = '#' + tag.toLowerCase() + ' ';
      filterItems(filterInput, dropdownList);
      const visible = Array.from(dropdownList.querySelectorAll('.dropdown-item'))
        .filter(item => item.id !== 'tag-row' && item.id !== 'actions' && item.style.display !== 'none');
      if (isMulti && chipsDiv && hiddenInput) {
        visible.forEach(item => addChip(chipsDiv, hiddenInput, item));
        filterInput.value = '';
        filterInput.oldvalue = '';
        filterItems(filterInput, dropdownList);
      } else if (hiddenInput && visible.length > 0) {
        const first = visible[0];
        filterInput.value = first.textContent.trim();
        filterInput.oldvalue = '';
        hiddenInput.value = first.id;
        dropdownList.style.display = 'none';
      }
    });
    tagRow.appendChild(link);
  }
} // renderTagRow

function filterItems(filterInput, dropdownList) {
  const dd = dropdownList.closest('.dropdown');
  const scoped = dd ? dd.querySelector('[data-brewtype-scope]') : null;
  const selbrewtype = scoped || document.getElementById("selbrewtype");
  const filter = filterInput.value.toLowerCase();
  const isTagFilter      = filter.startsWith('#');
  const isLocationFilter = !isTagFilter && filter.startsWith('@');
  let searchTerm = filter;

  // Compute country filter value for region dropdowns (data-country-input attribute)
  const dropdownContainer = dropdownList.closest('.dropdown');
  const countryInputName  = dropdownContainer ? dropdownContainer.getAttribute('data-country-input') : null;
  let countryFilterVal = '';
  if (countryInputName) {
    const countryHidden = document.querySelector("input[type=hidden][name='" + countryInputName + "']");
    countryFilterVal = (countryHidden ? countryHidden.value : '').trim().toLowerCase();
  }

  // Manage tag-suggestion row and actions row visibility
  const tagRow     = getOrCreateTagRow(dropdownList);
  const actionsItem = dropdownList.querySelector('[id="actions"]');
  if (isTagFilter) {
    if (actionsItem) actionsItem.style.display = 'none';
    tagRow.style.display = '';
    dropdownList.scrollTop = 0;
    renderTagRow(tagRow, filter.substring(1), dropdownList, filterInput, selbrewtype);
  } else {
    tagRow.style.display = 'none';
    // actionsItem visibility is handled by the normal text-match pass below
  }

  if (isLocationFilter) {
    searchTerm = filter.substring(1);
  }

  Array.from(dropdownList.children).forEach(item => {
    if (item.id === 'tag-row') return; // managed above
    if (isTagFilter && item.id === 'actions') return; // already hidden above

    let disp = '';
    const brewtype = item.getAttribute("brewtype");
    if (selbrewtype && brewtype && selbrewtype.value !== brewtype) {
      disp = 'none';
    }
    const selloctype = document.getElementById("selloctype");
    const loctype = item.getAttribute("loctype");
    if (disp === '' && selloctype && loctype && selloctype.value !== loctype) {
      disp = 'none';
    }

    // Region filtering: hide items whose regioncountry doesn't match the selected country
    if (countryFilterVal && disp === '') {
      const rc = (item.getAttribute('regioncountry') || '').toLowerCase();
      if (rc && rc !== countryFilterVal) disp = 'none';
    }

    if (isTagFilter) {
      const tagSearch = filter.substring(1);
      const isExact = tagSearch.endsWith(' ');
      const searchKey = isExact ? tagSearch.trimEnd() : tagSearch;
      const rawTags = (item.getAttribute('tags') || '').trim();
      if (searchKey === '') {
        if (!rawTags) disp = 'none';
      } else {
        const tagList = rawTags ? rawTags.split(/\s+/).filter(t => t) : [];
        const searchKeys = searchKey.split(',').map(s => s.trim()).filter(s => s);
        if (isExact) {
          if (!searchKeys.some(sk => tagList.some(t => t.toLowerCase() === sk))) disp = 'none';
        } else {
          if (!searchKeys.some(sk => tagList.some(t => t.toLowerCase().startsWith(sk)))) disp = 'none';
        }
      }
    // Filter by location (seenat) if starts with @, otherwise by display text with tokenized matching
    } else if (isLocationFilter) {
      const seenat  = (item.getAttribute("seenat")  || "").toLowerCase();
      const country = (item.getAttribute("country") || "").toLowerCase();
      const region  = (item.getAttribute("region")  || "").toLowerCase();
      const locFilter = [seenat, country, region].filter(Boolean).join(' ');
      if (!_matchAlternatives(locFilter, searchTerm, 'contains')) {
        disp = 'none';
      }
    } else {
      const tokens = _tokenizeFilterInput(searchTerm);
      const itemText = item.textContent.toLowerCase();
      const matchAll = tokens.length === 0 || tokens.every(function(token) {
        let term = token;
        let mode = 'contains';
        if (term.startsWith('-') && term.length > 1) {
          mode = 'not_contains';
          term = term.substring(1);
        } else if (term.startsWith('=') && term.length > 1) {
          mode = 'exact';
          term = term.substring(1);
        }
        return _matchAlternatives(itemText, term, mode);
      });
      if (!matchAll) {
        disp = 'none';
      }
    }

    item.style.display = disp;
  });
}


// Enable editing mode for forms that start in display-only mode
function enableEditing(form) {
  // Enable all disabled inputs
  const inputs = form.querySelectorAll('input[disabled], textarea[disabled], select[disabled]');
  inputs.forEach(input => input.removeAttribute('disabled'));

  // Enable dropdown filters
  const dropdownFilters = form.querySelectorAll('.dropdown-filter');
  dropdownFilters.forEach(filter => filter.removeAttribute('disabled'));

  // Show geo edit links
  const geoLinks = form.querySelectorAll('.geo-edit-links');
  geoLinks.forEach(link => link.hidden = false);

  // Show barcode scan links
  const barcodeLinks = form.querySelectorAll('.barcode-scan-link');
  barcodeLinks.forEach(link => link.hidden = false);

  // Hide URL preview icons while editing
  const urlPreviews = form.querySelectorAll('.url-preview');
  urlPreviews.forEach(a => a.style.display = 'none');

  // Show tags-available sections and chip-remove links
  const tagsAvailableDivs = form.querySelectorAll('.tags-available');
  tagsAvailableDivs.forEach(div => div.hidden = false);
  const tagChipRemoves = form.querySelectorAll('.tags-input .chip-remove');
  tagChipRemoves.forEach(a => a.hidden = false);

  // Hide Edit button, show Submit button(s)
  const editBtn = form.querySelector('.edit-enable-btn');
  if (editBtn) editBtn.hidden = true;

  const submitBtns = form.querySelectorAll('.edit-submit-btn');
  submitBtns.forEach(btn => btn.hidden = false);

  // Focus first enabled input
  const firstInput = form.querySelector('input:not([type=hidden]):not([disabled])');
  if (firstInput) firstInput.focus();

}

// Helper to find the location with smallest distance, and to select that
function selectNearest(dropdownId) {
  const root = document.querySelector(dropdownId);
  if (!root) {
    console.log("Did not find ", dropdownId);
    return;
  }
  if (!navigator.geolocation) {
    console.log("Geolocation is not supported by your browser.");
    return;
  }

  navigator.geolocation.getCurrentPosition(
    function(pos) {
      if (lastKnownPosition) {
        const moved = haversineKm(lastKnownPosition.lat, lastKnownPosition.lon, pos.coords.latitude, pos.coords.longitude);
        if (moved >= MOVEMENT_THRESHOLD_KM) {
          lastKnownPosition = { lat: pos.coords.latitude, lon: pos.coords.longitude };
          lastPositionTime = Date.now();
          geotablecells(pos);
        }
      }
      const items = root.querySelectorAll('.dropdown-item');
      let best = null, min = Infinity;

      items.forEach(item => {
        if (item.id === 'actions' || item.id === 'tag-row') return;

        const span = item.querySelector('span[lat]');
        if (!span) return;

        const lat = parseFloat(span.getAttribute('lat'));
        const lon = parseFloat(span.getAttribute('lon'));
        if (isNaN(lat) || isNaN(lon)) return;

        const dist = haversineKm(pos.coords.latitude, pos.coords.longitude, lat, lon);
        if (dist < min) {
          min = dist;
          best = item;
        }
      });

      if (best) {
        const filterInput = root.querySelector('.dropdown-filter');
        const hiddenInput = root.querySelector('input[type=hidden]');
        if (filterInput) filterInput.value = best.textContent.trim();
        if (hiddenInput) {
          hiddenInput.value = best.id;
          hiddenInput.dispatchEvent(new Event('input'));
        }
      } else {
        console.log("No locations with valid coordinates found.");
      }
    },
    function(err) {
      console.log("Geo Error: " + err.message);
    }
  );
}


// Help popup (used by inputform help-link buttons and main glass form)
var helpPopupEl = null;

function showHelpPopup(text, fieldEl) {
  hideHelpPopup();
  var popup = document.createElement('div');
  popup.className = 'help-popup';
  popup.innerHTML = '<span class="help-popup-close">&times;</span><div>' +
    text.replace(/\n/g, '<br>') + '</div>';
  document.body.appendChild(popup);
  helpPopupEl = popup;

  var closeBtn = popup.querySelector('.help-popup-close');
  closeBtn.addEventListener('click', function(e) {
    e.stopPropagation();
    hideHelpPopup();
  });

  var rect = fieldEl.getBoundingClientRect();
  var pw = popup.offsetWidth || 280;
  var ph = popup.offsetHeight || 200;

  var top = rect.bottom + 4;
  var left = rect.left;

  if (top + ph > window.innerHeight - 10) {
    top = rect.top - ph - 4;
    if (top < 10) top = 10;
  }
  if (left + pw > window.innerWidth - 10) {
    left = window.innerWidth - pw - 10;
  }
  if (left < 10) left = 10;

  popup.style.top = top + 'px';
  popup.style.left = left + 'px';
}

function hideHelpPopup() {
  if (helpPopupEl) {
    helpPopupEl.remove();
    helpPopupEl = null;
  }
}

// Close help popup when clicking outside (on any .help-link too)
document.addEventListener('click', function(e) {
  if (!helpPopupEl) return;
  if (helpPopupEl.contains(e.target)) return;
  if (e.target.closest('.help-link')) return;
  hideHelpPopup();
});

// Page-level feedback on any form submit or navigating link click: dim the page
function dimPage() {
  document.body.classList.add('page-submitting');
}
// True when the click/submit will not unload this document (new tab/window),
// because then the dim would never be cleared.
function opensElsewhere(el, event) {
  var target = el.getAttribute('target') || '';
  if (target && target !== '_self') return true;
  if (event && event.type === 'click' &&
      (event.button !== 0 || event.ctrlKey || event.metaKey ||
       event.shiftKey || event.altKey)) return true;
  return false;
}
document.addEventListener('submit', function (e) {
  if (opensElsewhere(e.target, e)) return;
  dimPage();
});
document.addEventListener('click', function (e) {
  var a = e.target.closest('a[href]');
  if (!a) return;
  var href = a.getAttribute('href') || '';
  // Skip same-page anchors, javascript:, mailto:, tel:, and JS-handled links
  if (href.indexOf('#') === 0 || href.indexOf('javascript:') === 0 ||
      href.indexOf('mailto:') === 0 || href.indexOf('tel:') === 0) return;
  if (a.getAttribute('onclick')) return;
  if (opensElsewhere(a, e)) return;
  dimPage();
});
// Clear a stale dim when the page is restored from the back/forward cache
window.addEventListener('pageshow', function () {
  document.body.classList.remove('page-submitting');
});

