/* OverPulse PlayHub Store preview.
 * Local demo wallet and partner application generator.
 * No network calls, no real payments, no remote storage.
 */
(function () {
  "use strict";

  var STORAGE_KEY = "overpulse-playhub-demo-wallet-v1";
  var STARTING_COINS = 250;
  var memoryState = { coins: STARTING_COINS, ledger: [] };

  function clone(value) {
    return JSON.parse(JSON.stringify(value));
  }

  function cleanText(value, fallback) {
    var text = String(value == null ? "" : value).replace(/\s+/g, " ").trim();
    if (!text) return fallback || "";
    return text.slice(0, 120);
  }

  function normalize(raw) {
    if (!raw || typeof raw !== "object") return clone(memoryState);
    var coins = Number(raw.coins);
    if (!isFinite(coins) || coins < 0) coins = STARTING_COINS;
    coins = Math.floor(coins);
    var ledger = Array.isArray(raw.ledger) ? raw.ledger.slice(0, 12).map(function (item) {
      return {
        label: cleanText(item && item.label, "Demo activity"),
        delta: Math.trunc(Number(item && item.delta) || 0)
      };
    }) : [];
    return { coins: coins, ledger: ledger };
  }

  function load() {
    try {
      var raw = window.localStorage.getItem(STORAGE_KEY);
      if (!raw) return clone(memoryState);
      return normalize(JSON.parse(raw));
    } catch (error) {
      return normalize(memoryState);
    }
  }

  function save(state) {
    memoryState = normalize(state);
    try {
      window.localStorage.setItem(STORAGE_KEY, JSON.stringify(memoryState));
    } catch (error) {
      /* Storage may be blocked; the in-memory wallet still works for this tab. */
    }
    return clone(memoryState);
  }

  var state = load();

  function addLedger(label, delta) {
    state.ledger.unshift({ label: cleanText(label, "Demo activity"), delta: delta });
    state.ledger = state.ledger.slice(0, 12);
  }

  function formatCoins(amount) {
    var value = Math.trunc(Number(amount) || 0);
    return value.toLocaleString("en-US") + (Math.abs(value) === 1 ? " coin" : " coins");
  }

  function grant(amount, label) {
    var add = Math.max(1, Math.min(500, Math.trunc(Number(amount) || 0)));
    state.coins += add;
    addLedger(label || "Demo top-up", add);
    save(state);
    return clone(state);
  }

  function support(creator, cost) {
    var name = cleanText(creator, "Sample creator");
    var price = Math.max(1, Math.trunc(Number(cost) || 0));
    if (price > state.coins) {
      return { ok: false, reason: "not-enough-coins", state: clone(state), cost: price, creator: name };
    }
    state.coins -= price;
    addLedger("Demo support: " + name, -price);
    save(state);
    return { ok: true, state: clone(state), cost: price, creator: name };
  }

  function resetWallet() {
    state = { coins: STARTING_COINS, ledger: [] };
    save(state);
    return clone(state);
  }

  function getState() {
    return clone(state);
  }

  function buildPartnerApplication(data) {
    var input = data || {};
    var creator = cleanText(input.creator, "(not provided)");
    var contact = cleanText(input.contact, "(not provided)");
    var project = cleanText(input.project, "(not provided)");
    var tier = cleanText(input.tier, "Free games + optional coin tips");
    var notes = cleanText(input.notes, "(none)");
    return [
      "OverPulse PlayHub — Partner Application (DEMO PREVIEW)",
      "======================================================",
      "",
      "Creator / studio: " + creator,
      "Contact handle: " + contact,
      "Project / game title: " + project,
      "Planned support tier: " + tier,
      "Notes: " + notes,
      "",
      "Status: DEMO ONLY — not submitted",
      "",
      "This text was generated locally in the browser. Nothing was sent to",
      "OverPulse or any server. No contract, payment, or payout is created.",
      "PlayHub games are free; creator support is optional.",
      "Real partner payouts are not live and require identity, tax, payment,",
      "fraud, and legal checks first."
    ].join("\n");
  }

  function render() {
    if (typeof document === "undefined") return;
    var balance = document.querySelector("[data-op-wallet-balance]");
    if (balance) balance.textContent = formatCoins(state.coins);

    var ledger = document.querySelector("[data-op-wallet-ledger]");
    if (ledger) {
      ledger.textContent = "";
      if (!state.ledger.length) {
        var empty = document.createElement("li");
        empty.className = "ledger-empty";
        empty.textContent = "No demo activity yet.";
        ledger.appendChild(empty);
      } else {
        state.ledger.forEach(function (entry) {
          var item = document.createElement("li");
          var label = document.createElement("span");
          label.textContent = entry.label;
          var amount = document.createElement("strong");
          amount.className = entry.delta >= 0 ? "ledger-plus" : "ledger-minus";
          amount.textContent = (entry.delta >= 0 ? "+" : "−") + formatCoins(Math.abs(entry.delta));
          item.appendChild(label);
          item.appendChild(amount);
          ledger.appendChild(item);
        });
      }
    }
  }

  function setStatus(selector, message) {
    var node = document.querySelector(selector);
    if (node) node.textContent = message;
  }

  function init() {
    if (typeof document === "undefined") return;
    render();

    var grantButton = document.querySelector("[data-op-grant]");
    if (grantButton) {
      grantButton.addEventListener("click", function () {
        grant(50, "Demo top-up");
        render();
        setStatus("[data-op-wallet-status]", "Added 50 demo coins. Balance: " + formatCoins(state.coins) + ".");
      });
    }

    var resetButton = document.querySelector("[data-op-reset]");
    if (resetButton) {
      resetButton.addEventListener("click", function () {
        resetWallet();
        render();
        setStatus("[data-op-wallet-status]", "Demo wallet reset to " + formatCoins(STARTING_COINS) + ".");
      });
    }

    var supportButtons = document.querySelectorAll("[data-op-support]");
    Array.prototype.forEach.call(supportButtons, function (button) {
      button.addEventListener("click", function () {
        var result = support(button.getAttribute("data-creator"), button.getAttribute("data-cost"));
        render();
        if (result.ok) {
          var sent = result.cost === 1 ? "1 demo coin" : result.cost.toLocaleString("en-US") + " demo coins";
          setStatus("[data-op-wallet-status]", "Sent " + sent + " to " + result.creator + ". Balance: " + formatCoins(result.state.coins) + ".");
        } else {
          setStatus("[data-op-wallet-status]", "Not enough demo coins for " + result.creator + " (" + formatCoins(result.cost) + "). Add demo coins or reset the wallet.");
        }
      });
    });

    var form = document.querySelector("[data-op-partner-form]");
    var output = document.querySelector("[data-op-partner-output]");
    var copyButton = document.querySelector("[data-op-partner-copy]");
    var clearButton = document.querySelector("[data-op-partner-clear]");

    if (form && output) {
      form.addEventListener("submit", function (event) {
        event.preventDefault();
        var required = form.querySelectorAll("[required]");
        var valid = true;
        Array.prototype.forEach.call(required, function (field) {
          if (!field.checkValidity()) valid = false;
        });
        if (!valid) {
          form.reportValidity();
          setStatus("[data-op-partner-status]", "Fill in the required fields and confirm the demo checkbox.");
          return;
        }
        output.value = buildPartnerApplication({
          creator: form.elements.creator.value,
          contact: form.elements.contact.value,
          project: form.elements.project.value,
          tier: form.elements.tier.value,
          notes: form.elements.notes.value
        });
        if (copyButton) copyButton.disabled = false;
        setStatus("[data-op-partner-status]", "Application preview generated locally. Nothing was sent.");
      });
    }

    if (copyButton && output) {
      copyButton.addEventListener("click", function () {
        if (!output.value) return;
        output.focus();
        output.select();
        var copied = false;
        try {
          copied = document.execCommand("copy");
        } catch (error) {
          copied = false;
        }
        setStatus("[data-op-partner-status]", copied ? "Application text copied." : "Text selected. Press Ctrl+C or long-press to copy.");
      });
    }

    if (clearButton && form && output) {
      clearButton.addEventListener("click", function () {
        form.reset();
        output.value = "";
        if (copyButton) copyButton.disabled = true;
        setStatus("[data-op-partner-status]", "Form cleared. No application generated.");
      });
    }

    if (output) {
      output.disabled = false;
      output.readOnly = true;
    }
  }

  var OverPulseStore = {
    version: "1.0.0",
    storageKey: STORAGE_KEY,
    startingCoins: STARTING_COINS,
    getState: getState,
    formatCoins: formatCoins,
    grant: function (amount, label) { var next = grant(amount, label); render(); return next; },
    support: function (creator, cost) { var result = support(creator, cost); render(); return result; },
    resetWallet: function () { var next = resetWallet(); render(); return next; },
    buildPartnerApplication: buildPartnerApplication,
    render: render
  };

  if (typeof window !== "undefined") {
    window.OverPulseStore = OverPulseStore;
    if (typeof document !== "undefined") {
      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", init);
      } else {
        init();
      }
    }
  }
  if (typeof module !== "undefined" && module.exports) {
    module.exports = OverPulseStore;
  }
})();
