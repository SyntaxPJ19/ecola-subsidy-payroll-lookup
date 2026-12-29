/* ============================================================================
   ECOLA & SUBSIDY PAYROLL LOOKUP — Frontend Search & Lookup Controller
   Schools Division of Escalante City | Personnel Section
   Zero dependencies, zero query logging, strict safe DOM rendering.
   ============================================================================ */
(function () {
  "use strict";

  // Single-initialization guard prevents duplicate event listeners
  if (window.__ECOLA_PORTAL_INITIALIZED__) {
    return;
  }
  window.__ECOLA_PORTAL_INITIALIZED__ = true;

  const DATA_URL = "./data/payroll-data.json";
  const MAX_SUGGESTIONS = 15;
  const LOADING_DELAY_MS = 150;

  // DOM References
  const searchInput = document.getElementById("employee-search");
  const inlineClearBtn = document.getElementById("inline-clear-btn");
  const loadingIndicator = document.getElementById("loading-indicator");
  const suggestionsPanel = document.getElementById("suggestions-panel");
  const suggestionsListbox = document.getElementById("suggestions-listbox");
  const suggestionsFooter = document.getElementById("suggestions-footer");
  const noResultsBox = document.getElementById("no-results-box");
  const searchHint = document.getElementById("search-hint");
  const loadError = document.getElementById("load-error");
  const loadErrorMessage = document.getElementById("load-error-message");
  const retryLoadBtn = document.getElementById("retry-load-btn");
  const resultCard = document.getElementById("result-card");
  const resultName = document.getElementById("result-name");
  const resultCluster = document.getElementById("result-cluster");
  const resultNumber = document.getElementById("result-number");
  const clearSearchBtn = document.getElementById("clear-search-btn");
  const srAnnouncer = document.getElementById("sr-announcer");
  const searchFieldGroup = searchInput ? searchInput.closest(".search-field-group") : null;

  if (!searchInput || !suggestionsListbox || !resultCard) {
    return;
  }

  // Application State
  let indexedRecords = [];
  let isDataLoaded = false;
  let isLoading = false;
  let loadingTimer = null;
  let currentMatches = [];
  let activeIndex = -1;
  let selectedRecord = null;
  let lastQuery = "";

  // ---------------------------------------------------------------------------
  // Text Normalization & Indexing (handles Ñ, Ń, Ň, spacing, punctuation)
  // ---------------------------------------------------------------------------
  function foldDiacritics(str) {
    return String(str || "")
      .normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .toLowerCase();
  }

  function normalizeSpaced(str) {
    return foldDiacritics(str)
      .replace(/[.,\-\/'"’`()]+/g, " ")
      .replace(/\s+/g, " ")
      .trim();
  }

  function normalizeCompact(str) {
    return foldDiacritics(str).replace(/[^a-z0-9]/g, "");
  }

  function buildCharFoldedMap(original) {
    // Maps each character position in folded string back to original index range
    let folded = "";
    const origStarts = [];
    const origEnds = [];
    for (let i = 0; i < original.length; i++) {
      const ch = original[i];
      const f = foldDiacritics(ch);
      for (let j = 0; j < f.length; j++) {
        folded += f[j];
        origStarts.push(i);
        origEnds.push(i + 1);
      }
    }
    return { folded, origStarts, origEnds };
  }

  function prepareRecords(rawRecords) {
    if (!Array.isArray(rawRecords)) {
      return [];
    }

    const seenExact = new Set();
    const cleaned = [];
    const nameCounts = new Map();

    for (let i = 0; i < rawRecords.length; i++) {
      const item = rawRecords[i];
      if (!item || typeof item !== "object") {
        continue;
      }

      const name = typeof item.name === "string" ? item.name.trim() : String(item.name || "").trim();
      if (!name) {
        continue; // Skip blank employee rows
      }

      const rawCluster = item.cluster == null ? "" : String(item.cluster).trim();
      const rawNumber = item.payrollNumber == null ? "" : String(item.payrollNumber).trim();
      const cluster = rawCluster || "Not Specified";
      const payrollNumber = rawNumber || "Not Assigned";

      const canonicalName = name.replace(/\s+/g, " ").toUpperCase();
      const exactKey = canonicalName + "|" + cluster.toUpperCase() + "|" + payrollNumber.toUpperCase();
      if (seenExact.has(exactKey)) {
        continue; // Prevent exact duplicate suggestions
      }
      seenExact.add(exactKey);

      nameCounts.set(canonicalName, (nameCounts.get(canonicalName) || 0) + 1);

      const normSpaced = normalizeSpaced(name);
      const normCompact = normalizeCompact(name);
      const tokens = normSpaced ? normSpaced.split(" ") : [];

      cleaned.push({
        id: "emp-" + cleaned.length,
        name,
        cluster,
        payrollNumber,
        canonicalName,
        normSpaced,
        normCompact,
        tokens,
        isDuplicateName: false,
        disambiguator: ""
      });
    }

    // Compute disambiguator ONLY for records that share an identical employee name
    const dupClusterCounts = new Map();
    for (let i = 0; i < cleaned.length; i++) {
      const rec = cleaned[i];
      if (nameCounts.get(rec.canonicalName) > 1) {
        rec.isDuplicateName = true;
        const ncKey = rec.canonicalName + "|" + rec.cluster.toUpperCase();
        dupClusterCounts.set(ncKey, (dupClusterCounts.get(ncKey) || 0) + 1);
      }
    }

    const dupClusterSeen = new Map();
    for (let i = 0; i < cleaned.length; i++) {
      const rec = cleaned[i];
      if (!rec.isDuplicateName) {
        continue;
      }
      const ncKey = rec.canonicalName + "|" + rec.cluster.toUpperCase();
      if (dupClusterCounts.get(ncKey) > 1) {
        const idx = (dupClusterSeen.get(ncKey) || 0) + 1;
        dupClusterSeen.set(ncKey, idx);
        rec.disambiguator = rec.cluster + " \u2022 #" + idx;
      } else {
        rec.disambiguator = rec.cluster;
      }
    }

    cleaned.sort(function (a, b) {
      return a.name.localeCompare(b.name, "en", { sensitivity: "base" });
    });

    return cleaned;
  }

  // ---------------------------------------------------------------------------
  // Relevance Search & Scoring
  // ---------------------------------------------------------------------------
  function scoreRecord(rec, qSpaced, qCompact, qTokens) {
    if (!qTokens.length && !qCompact) {
      return -1;
    }

    let tokenMatched = true;
    let allPrefixDistinct = true;
    const usedTokenIdx = new Set();
    let matchedTokenCountPrefix = 0;

    for (let i = 0; i < qTokens.length; i++) {
      const t = qTokens[i];
      let foundThis = false;
      let foundPrefixFree = -1;
      let foundAnyPrefix = false;

      if (t.length === 1) {
        // Single character token must prefix-match a name token (e.g. middle initial "r")
        for (let j = 0; j < rec.tokens.length; j++) {
          if (rec.tokens[j].startsWith(t)) {
            foundThis = true;
            foundAnyPrefix = true;
            if (foundPrefixFree === -1 && !usedTokenIdx.has(j)) {
              foundPrefixFree = j;
            }
          }
        }
      } else {
        for (let j = 0; j < rec.tokens.length; j++) {
          const rt = rec.tokens[j];
          if (rt.startsWith(t)) {
            foundThis = true;
            foundAnyPrefix = true;
            if (foundPrefixFree === -1 && !usedTokenIdx.has(j)) {
              foundPrefixFree = j;
            }
          } else if (rt.indexOf(t) !== -1) {
            foundThis = true;
          }
        }
        if (!foundThis && rec.normCompact.indexOf(t) !== -1) {
          foundThis = true;
        }
      }

      if (!foundThis) {
        tokenMatched = false;
        break;
      }
      if (foundAnyPrefix) {
        matchedTokenCountPrefix++;
      }
      if (foundPrefixFree !== -1) {
        usedTokenIdx.add(foundPrefixFree);
      } else {
        allPrefixDistinct = false;
      }
    }

    const compactFallback =
      !tokenMatched &&
      qCompact.length >= 2 &&
      rec.normCompact.indexOf(qCompact) !== -1;

    if (!tokenMatched && !compactFallback) {
      return -1;
    }

    // Scoring tiers (higher is better)
    if (rec.normSpaced === qSpaced) {
      return 1000;
    }
    if (qSpaced && rec.normSpaced.startsWith(qSpaced)) {
      return 900;
    }
    if (qCompact && rec.normCompact.startsWith(qCompact)) {
      return 850;
    }
    if (tokenMatched && allPrefixDistinct) {
      // Surname prefix match gets a slight boost over other token orderings
      const firstTokenMatchesSurname = rec.tokens.length > 0 && rec.tokens[0].startsWith(qTokens[0]);
      return firstTokenMatchesSurname ? 800 : 750;
    }
    if (tokenMatched && matchedTokenCountPrefix === qTokens.length) {
      return 680;
    }
    if (tokenMatched && qSpaced && rec.normSpaced.indexOf(qSpaced) !== -1) {
      return 620;
    }
    if (tokenMatched) {
      return 520 + matchedTokenCountPrefix * 10;
    }
    return 400; // compact fallback (e.g. "joeann" vs "J OE-ANN", "delos" vs "DE LOS")
  }

  function findMatches(query) {
    const qSpaced = normalizeSpaced(query);
    const qCompact = normalizeCompact(query);
    const qTokens = qSpaced ? qSpaced.split(" ") : [];

    if (!qTokens.length && !qCompact) {
      return { total: 0, items: [] };
    }

    const scored = [];
    for (let i = 0; i < indexedRecords.length; i++) {
      const rec = indexedRecords[i];
      const score = scoreRecord(rec, qSpaced, qCompact, qTokens);
      if (score > 0) {
        scored.push({ rec, score });
      }
    }

    scored.sort(function (a, b) {
      if (b.score !== a.score) {
        return b.score - a.score;
      }
      return a.rec.name.localeCompare(b.rec.name, "en", { sensitivity: "base" });
    });

    return {
      total: scored.length,
      items: scored.slice(0, MAX_SUGGESTIONS).map(function (s) { return s.rec; }),
      qTokens
    };
  }

  // ---------------------------------------------------------------------------
  // Safe DOM Highlighting (zero innerHTML interpolation of employee data)
  // ---------------------------------------------------------------------------
  function appendHighlightedName(container, name, qTokens) {
    if (!qTokens || !qTokens.length) {
      container.textContent = name;
      return;
    }

    const map = buildCharFoldedMap(name);
    const folded = map.folded;
    const ranges = [];

    for (let i = 0; i < qTokens.length; i++) {
      const tok = qTokens[i];
      if (!tok) {
        continue;
      }

      if (tok.length === 1) {
        // Highlight single-letter token only at word starts
        const regex = new RegExp("(^|[\\s.,\\-\\/])(" + tok.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + ")", "g");
        let m;
        while ((m = regex.exec(folded)) !== null) {
          const start = m.index + m[1].length;
          const end = start + m[2].length;
          ranges.push([map.origStarts[start], map.origEnds[end - 1]]);
          break;
        }
      } else {
        const idx = folded.indexOf(tok);
        if (idx !== -1) {
          ranges.push([map.origStarts[idx], map.origEnds[idx + tok.length - 1]]);
        }
      }
    }

    if (!ranges.length) {
      container.textContent = name;
      return;
    }

    // Merge overlapping highlight ranges
    ranges.sort(function (a, b) { return a[0] - b[0]; });
    const merged = [ranges[0].slice()];
    for (let i = 1; i < ranges.length; i++) {
      const prev = merged[merged.length - 1];
      if (ranges[i][0] <= prev[1]) {
        prev[1] = Math.max(prev[1], ranges[i][1]);
      } else {
        merged.push(ranges[i].slice());
      }
    }

    let cursor = 0;
    for (let i = 0; i < merged.length; i++) {
      const start = merged[i][0];
      const end = merged[i][1];
      if (start > cursor) {
        container.appendChild(document.createTextNode(name.slice(cursor, start)));
      }
      const mark = document.createElement("mark");
      mark.className = "suggestion-mark";
      mark.textContent = name.slice(start, end);
      container.appendChild(mark);
      cursor = end;
    }
    if (cursor < name.length) {
      container.appendChild(document.createTextNode(name.slice(cursor)));
    }
  }

  // ---------------------------------------------------------------------------
  // UI Helpers
  // ---------------------------------------------------------------------------
  function announce(message) {
    if (!srAnnouncer) {
      return;
    }
    srAnnouncer.textContent = "";
    window.setTimeout(function () {
      srAnnouncer.textContent = message;
    }, 10);
  }

  function updateClearVisibility() {
    if (!inlineClearBtn) {
      return;
    }
    const shouldShow = searchInput.value.length > 0 || selectedRecord !== null;
    inlineClearBtn.hidden = isLoading || !shouldShow;
  }

  function closeDropdown() {
    suggestionsPanel.hidden = true;
    suggestionsListbox.textContent = "";
    suggestionsFooter.hidden = true;
    suggestionsFooter.textContent = "";
    noResultsBox.hidden = true;
    searchInput.setAttribute("aria-expanded", "false");
    searchInput.removeAttribute("aria-activedescendant");
    activeIndex = -1;
  }

  function setActiveOption(newIndex) {
    const items = suggestionsListbox.querySelectorAll(".suggestion-item");
    if (!items.length) {
      activeIndex = -1;
      searchInput.removeAttribute("aria-activedescendant");
      return;
    }

    if (activeIndex >= 0 && items[activeIndex]) {
      items[activeIndex].classList.remove("is-active");
      items[activeIndex].setAttribute("aria-selected", "false");
    }

    activeIndex = newIndex;
    if (activeIndex >= 0 && items[activeIndex]) {
      const el = items[activeIndex];
      el.classList.add("is-active");
      el.setAttribute("aria-selected", "true");
      searchInput.setAttribute("aria-activedescendant", el.id);
      if (typeof el.scrollIntoView === "function") {
        el.scrollIntoView({ block: "nearest" });
      }
    } else {
      searchInput.removeAttribute("aria-activedescendant");
    }
  }

  function createArrowIcon() {
    const svgNS = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(svgNS, "svg");
    svg.setAttribute("class", "suggestion-arrow");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("width", "16");
    svg.setAttribute("height", "16");
    svg.setAttribute("fill", "none");
    svg.setAttribute("stroke", "currentColor");
    svg.setAttribute("stroke-width", "2.2");
    svg.setAttribute("stroke-linecap", "round");
    svg.setAttribute("stroke-linejoin", "round");
    svg.setAttribute("aria-hidden", "true");

    const path = document.createElementNS(svgNS, "path");
    path.setAttribute("d", "M9 6l6 6-6 6");
    svg.appendChild(path);
    return svg;
  }

  function renderSuggestions(query) {
    if (!isDataLoaded) {
      return;
    }

    const trimmed = query.trim();
    if (!trimmed) {
      currentMatches = [];
      closeDropdown();
      if (searchHint) {
        searchHint.hidden = false;
      }
      return;
    }

    const result = findMatches(trimmed);
    currentMatches = result.items;
    suggestionsListbox.textContent = "";
    activeIndex = -1;
    searchInput.removeAttribute("aria-activedescendant");

    if (searchHint) {
      searchHint.hidden = true;
    }

    if (result.total === 0) {
      suggestionsPanel.hidden = true;
      suggestionsFooter.hidden = true;
      noResultsBox.hidden = false;
      searchInput.setAttribute("aria-expanded", "false");
      announce("No matching employee found.");
      return;
    }

    noResultsBox.hidden = true;

    const fragment = document.createDocumentFragment();
    for (let i = 0; i < result.items.length; i++) {
      const rec = result.items[i];
      const li = document.createElement("li");
      li.id = "suggestion-opt-" + i;
      li.className = "suggestion-item";
      li.setAttribute("role", "option");
      li.setAttribute("aria-selected", "false");
      li.dataset.index = String(i);

      const nameSpan = document.createElement("span");
      nameSpan.className = "suggestion-name";
      appendHighlightedName(nameSpan, rec.name, result.qTokens);
      li.appendChild(nameSpan);

      // Show distinguishing label ONLY when multiple records share an identical name
      if (rec.isDuplicateName && rec.disambiguator) {
        const badge = document.createElement("span");
        badge.className = "suggestion-disambiguator";
        badge.textContent = rec.disambiguator;
        li.appendChild(badge);
      }

      li.appendChild(createArrowIcon());
      fragment.appendChild(li);
    }

    suggestionsListbox.appendChild(fragment);
    suggestionsPanel.hidden = false;
    searchInput.setAttribute("aria-expanded", "true");

    if (result.total > result.items.length) {
      suggestionsFooter.textContent =
        "Showing top " + result.items.length + " of " + result.total + " matches. Keep typing to narrow results.";
      suggestionsFooter.hidden = false;
    } else {
      suggestionsFooter.textContent = "";
      suggestionsFooter.hidden = true;
    }

    announce(
      result.total === 1
        ? "1 matching employee found."
        : result.total + " matching employees found. Use arrow keys or tap to select."
    );
  }

  function showResult(record) {
    selectedRecord = record;
    searchInput.value = record.name;
    lastQuery = record.name;

    resultName.textContent = record.name;
    resultCluster.textContent = record.cluster;
    resultNumber.textContent = record.payrollNumber;

    // Close suggestions & hide helper/empty states
    closeDropdown();
    if (searchHint) {
      searchHint.hidden = true;
    }
    updateClearVisibility();

    // Reveal card and cleanly restart entrance animation
    resultCard.hidden = false;
    resultCard.classList.remove("is-entering");
    void resultCard.offsetWidth;
    resultCard.classList.add("is-entering");

    announce(
      "Selected " + record.name + ". Payroll Cluster: " + record.cluster + ". Payroll Number: " + record.payrollNumber + "."
    );

    // Gently ensure card is visible on smaller mobile screens
    if (window.innerWidth <= 640 && typeof resultCard.scrollIntoView === "function") {
      window.setTimeout(function () {
        resultCard.scrollIntoView({ behavior: "smooth", block: "nearest" });
      }, 90);
    }
  }

  function clearSearch(shouldFocus) {
    selectedRecord = null;
    currentMatches = [];
    lastQuery = "";
    searchInput.value = "";
    resultCard.hidden = true;
    resultCard.classList.remove("is-entering");
    resultName.textContent = "\u2014";
    resultCluster.textContent = "\u2014";
    resultNumber.textContent = "\u2014";
    closeDropdown();
    if (searchHint) {
      searchHint.hidden = false;
    }
    updateClearVisibility();

    if (shouldFocus !== false) {
      searchInput.focus();
    }
    announce("Search cleared.");
  }

  // ---------------------------------------------------------------------------
  // Data Loading (with delayed loading spinner & clean retry error handling)
  // ---------------------------------------------------------------------------
  function setLoadingState(loading) {
    isLoading = loading;
    if (loadingTimer) {
      window.clearTimeout(loadingTimer);
      loadingTimer = null;
    }

    if (loading) {
      inlineClearBtn.hidden = true;
      // Show spinner only if fetch genuinely takes longer than 150ms
      loadingTimer = window.setTimeout(function () {
        if (isLoading) {
          loadingIndicator.hidden = false;
        }
      }, LOADING_DELAY_MS);
    } else {
      loadingIndicator.hidden = true;
      updateClearVisibility();
    }
  }

  async function loadPayrollData(forceReload) {
    if (isLoading) {
      return;
    }

    loadError.hidden = true;
    setLoadingState(true);

    try {
      const response = await fetch(DATA_URL, {
        method: "GET",
        cache: forceReload ? "no-cache" : "default",
        headers: { Accept: "application/json" }
      });

      if (!response.ok) {
        throw new Error("HTTP " + response.status);
      }

      const payload = await response.json();
      const rawList = Array.isArray(payload) ? payload : payload && payload.records;
      if (!Array.isArray(rawList)) {
        throw new Error("Invalid payroll data format");
      }

      indexedRecords = prepareRecords(rawList);
      isDataLoaded = true;
      setLoadingState(false);

      // If user typed while data was still loading, render suggestions immediately
      if (searchInput.value.trim().length > 0 && !selectedRecord) {
        renderSuggestions(searchInput.value);
      }
    } catch (_err) {
      isDataLoaded = false;
      setLoadingState(false);
      closeDropdown();
      loadErrorMessage.textContent =
        "The payroll directory could not be loaded right now. Please check your connection and try again.";
      loadError.hidden = false;
      announce("Error loading payroll directory.");
    }
  }

  // ---------------------------------------------------------------------------
  // Event Binding
  // ---------------------------------------------------------------------------
  function handleSelectionAtIndex(index) {
    if (index >= 0 && index < currentMatches.length) {
      showResult(currentMatches[index]);
    }
  }

  searchInput.addEventListener("input", function () {
    const val = searchInput.value;
    if (val === lastQuery && selectedRecord) {
      return;
    }
    lastQuery = val;

    // Clear previous selection once user edits the search query
    if (selectedRecord && val !== selectedRecord.name) {
      selectedRecord = null;
      resultCard.hidden = true;
      resultCard.classList.remove("is-entering");
    }

    updateClearVisibility();

    if (!isDataLoaded) {
      return;
    }

    renderSuggestions(val);
  });

  searchInput.addEventListener("keydown", function (event) {
    const key = event.key;
    const isDropdownOpen = !suggestionsPanel.hidden && currentMatches.length > 0;

    if (key === "ArrowDown") {
      if (isDropdownOpen) {
        event.preventDefault();
        const next = activeIndex < currentMatches.length - 1 ? activeIndex + 1 : 0;
        setActiveOption(next);
      } else if (searchInput.value.trim() && isDataLoaded) {
        event.preventDefault();
        renderSuggestions(searchInput.value);
        if (currentMatches.length > 0) {
          setActiveOption(0);
        }
      }
      return;
    }

    if (key === "ArrowUp") {
      if (isDropdownOpen) {
        event.preventDefault();
        const prev = activeIndex > 0 ? activeIndex - 1 : currentMatches.length - 1;
        setActiveOption(prev);
      }
      return;
    }

    if (key === "Home" && isDropdownOpen) {
      event.preventDefault();
      setActiveOption(0);
      return;
    }

    if (key === "End" && isDropdownOpen) {
      event.preventDefault();
      setActiveOption(currentMatches.length - 1);
      return;
    }

    if (key === "Enter") {
      if (isDropdownOpen) {
        event.preventDefault();
        if (activeIndex >= 0) {
          handleSelectionAtIndex(activeIndex);
        } else if (currentMatches.length === 1) {
          handleSelectionAtIndex(0);
        } else {
          // Do not arbitrarily pick when multiple records match (including identical names)
          setActiveOption(0);
        }
      }
      return;
    }

    if (key === "Escape") {
      if (isDropdownOpen || !noResultsBox.hidden) {
        event.preventDefault();
        closeDropdown();
      } else if (searchInput.value.length > 0) {
        event.preventDefault();
        clearSearch(true);
      }
    }
  });

  function reopenSuggestionsIfEligible() {
    if (isDataLoaded && !selectedRecord && searchInput.value.trim().length > 0 && suggestionsPanel.hidden) {
      renderSuggestions(searchInput.value);
    }
  }

  searchInput.addEventListener("focus", reopenSuggestionsIfEligible);
  searchInput.addEventListener("click", reopenSuggestionsIfEligible);

  // Use pointerdown/mousedown preventDefault so input blur doesn't eat taps/clicks
  suggestionsListbox.addEventListener("mousedown", function (event) {
    if (event.button !== 0) {
      return;
    }
    const option = event.target.closest(".suggestion-item");
    if (!option) {
      return;
    }
    event.preventDefault();
    const idx = parseInt(option.dataset.index || "-1", 10);
    handleSelectionAtIndex(idx);
  });

  // Also support direct click (e.g. accessibility/automated click dispatch)
  suggestionsListbox.addEventListener("click", function (event) {
    const option = event.target.closest(".suggestion-item");
    if (!option) {
      return;
    }
    const idx = parseInt(option.dataset.index || "-1", 10);
    if (!selectedRecord || currentMatches[idx] !== selectedRecord) {
      handleSelectionAtIndex(idx);
    }
  });

  // Track hover to keep keyboard highlight in sync
  suggestionsListbox.addEventListener("mousemove", function (event) {
    const option = event.target.closest(".suggestion-item");
    if (!option) {
      return;
    }
    const idx = parseInt(option.dataset.index || "-1", 10);
    if (idx !== activeIndex && idx >= 0) {
      setActiveOption(idx);
    }
  });

  // Close dropdown when clicking outside the search field group
  document.addEventListener("click", function (event) {
    if (searchFieldGroup && !searchFieldGroup.contains(event.target)) {
      if (!suggestionsPanel.hidden) {
        closeDropdown();
      }
    }
  });

  inlineClearBtn.addEventListener("click", function () {
    clearSearch(true);
  });

  clearSearchBtn.addEventListener("click", function () {
    clearSearch(true);
  });

  if (retryLoadBtn) {
    retryLoadBtn.addEventListener("click", function () {
      loadPayrollData(true);
    });
  }

  // Kick off single initial load
  loadPayrollData(false);
})();
