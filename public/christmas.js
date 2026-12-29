/* ============================================================================
   ECOLA & SUBSIDY PAYROLL LOOKUP — Festive Christmas Animation Controller
   Schools Division of Escalante City | Personnel Section
   Independent decorative layer: zero payroll interference, zero logging,
   zero innerHTML, visibility-aware pause, prefers-reduced-motion compliant.
   ============================================================================ */
(function () {
  "use strict";

  if (window.__ECOLA_XMAS_INITIALIZED__) {
    return;
  }
  window.__ECOLA_XMAS_INITIALIZED__ = true;

  var GREETINGS = [
    "Merry Christmas and a Prosperous New Year!",
    "Wishing You a Season Filled with Joy, Peace, and Happiness!",
    "May the Magic of Christmas Bring Warmth to Your Heart.",
    "Season\u2019s Greetings from the Schools Division of Escalante City!",
    "Celebrating the Spirit of Giving, Love, and Togetherness."
  ];

  var GREETING_INTERVAL_MS = 5500;
  var GREETING_FADE_MS = 450;
  var SANTA_DURATION_MS = 22200;
  var SANTA_PAUSE_MS = 10000;
  var SNOWMAN_RUN_MS = 18200;
  var SNOWMAN_WAVE_START_MS = 7400;
  var SNOWMAN_WAVE_END_MS = 10400;
  var SNOWMAN_PAUSE_MS = 9500;

  var reducedMotionQuery = window.matchMedia
    ? window.matchMedia("(prefers-reduced-motion: reduce)")
    : null;
  var isReducedMotion = Boolean(reducedMotionQuery && reducedMotionQuery.matches);
  var isTabHidden = document.hidden;

  var greetingIndex = 0;
  var greetingTextEl = document.getElementById("xmas-greeting-text");
  var santaEl = document.querySelector(".xmas-santa");
  var snowmanEl = document.querySelector(".xmas-snowman");
  var snowCanvas = document.getElementById("xmas-snow-canvas");

  var timers = [];
  var rafId = null;

  function scheduleTimeout(fn, delay) {
    var id = window.setTimeout(function () {
      var idx = timers.indexOf(id);
      if (idx !== -1) {
        timers.splice(idx, 1);
      }
      fn();
    }, delay);
    timers.push(id);
    return id;
  }

  function clearAllTimers() {
    for (var i = 0; i < timers.length; i++) {
      window.clearTimeout(timers[i]);
    }
    timers.length = 0;
  }

  // ---------------------------------------------------------------------------
  // 1. Rotating Christmas Greetings
  // ---------------------------------------------------------------------------
  function startGreetingRotation() {
    if (!greetingTextEl) {
      return;
    }
    greetingTextEl.textContent = GREETINGS[greetingIndex];

    if (isReducedMotion || isTabHidden) {
      return;
    }

    function rotateNext() {
      if (isTabHidden || isReducedMotion) {
        return;
      }
      greetingTextEl.classList.add("is-fading");
      scheduleTimeout(function () {
        greetingIndex = (greetingIndex + 1) % GREETINGS.length;
        greetingTextEl.textContent = GREETINGS[greetingIndex];
        greetingTextEl.classList.remove("is-fading");
        scheduleTimeout(rotateNext, GREETING_INTERVAL_MS);
      }, GREETING_FADE_MS);
    }

    scheduleTimeout(rotateNext, GREETING_INTERVAL_MS);
  }

  // ---------------------------------------------------------------------------
  // 2. Flying Santa Claus & Reindeer Sleigh Choreography
  // ---------------------------------------------------------------------------
  function triggerSantaPass() {
    if (!santaEl || isReducedMotion || isTabHidden) {
      return;
    }
    santaEl.classList.remove("is-flying");
    void santaEl.offsetWidth;
    santaEl.classList.add("is-flying");

    scheduleTimeout(function () {
      santaEl.classList.remove("is-flying");
      scheduleTimeout(triggerSantaPass, SANTA_PAUSE_MS);
    }, SANTA_DURATION_MS);
  }

  // ---------------------------------------------------------------------------
  // 3. Running Snowman Choreography (Trot -> Pause, Wave & Hop -> Trot Off)
  // ---------------------------------------------------------------------------
  function triggerSnowmanPass() {
    if (!snowmanEl || isReducedMotion || isTabHidden) {
      return;
    }
    snowmanEl.classList.remove("is-running", "is-waving");
    void snowmanEl.offsetWidth;
    snowmanEl.classList.add("is-running");

    scheduleTimeout(function () {
      if (!isTabHidden && !isReducedMotion) {
        snowmanEl.classList.add("is-waving");
      }
    }, SNOWMAN_WAVE_START_MS);

    scheduleTimeout(function () {
      snowmanEl.classList.remove("is-waving");
    }, SNOWMAN_WAVE_END_MS);

    scheduleTimeout(function () {
      snowmanEl.classList.remove("is-running", "is-waving");
      scheduleTimeout(triggerSnowmanPass, SNOWMAN_PAUSE_MS);
    }, SNOWMAN_RUN_MS);
  }

  // ---------------------------------------------------------------------------
  // 4. Lightweight Adaptive Canvas Snowfall
  // ---------------------------------------------------------------------------
  var ctx = snowCanvas && snowCanvas.getContext ? snowCanvas.getContext("2d") : null;
  var flakes = [];
  var viewW = window.innerWidth || 1280;
  var viewH = window.innerHeight || 720;
  var dpr = 1;

  function targetFlakeCount(width) {
    if (width <= 480) { return 20; }
    if (width <= 768) { return 30; }
    return 54;
  }

  function createFlake(randomY) {
    var radius = 1.4 + Math.random() * 2.9;
    return {
      x: Math.random() * viewW,
      y: randomY ? Math.random() * viewH : -radius - Math.random() * 40,
      r: radius,
      speedY: 0.42 + radius * 0.24 + Math.random() * 0.32,
      driftAmp: 0.35 + Math.random() * 0.65,
      phase: Math.random() * Math.PI * 2,
      phaseSpeed: 0.008 + Math.random() * 0.012,
      opacity: 0.36 + Math.random() * 0.46
    };
  }

  function resizeSnowCanvas() {
    if (!snowCanvas || !ctx) {
      return;
    }
    viewW = window.innerWidth || 1280;
    viewH = window.innerHeight || 720;
    dpr = Math.min(window.devicePixelRatio || 1, 2);

    snowCanvas.width = Math.round(viewW * dpr);
    snowCanvas.height = Math.round(viewH * dpr);
    snowCanvas.style.width = "";
    snowCanvas.style.height = "";
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    var desired = targetFlakeCount(viewW);
    while (flakes.length < desired) {
      flakes.push(createFlake(true));
    }
    if (flakes.length > desired) {
      flakes.length = desired;
    }

    if (isReducedMotion) {
      drawSnowFrame(false);
    }
  }

  function drawSnowFrame(advance) {
    if (!ctx) {
      return;
    }
    ctx.clearRect(0, 0, viewW, viewH);

    for (var i = 0; i < flakes.length; i++) {
      var f = flakes[i];
      if (advance) {
        f.phase += f.phaseSpeed;
        f.y += f.speedY;
        f.x += Math.sin(f.phase) * f.driftAmp;

        if (f.y > viewH + f.r + 6) {
          f.y = -f.r - 4;
          f.x = Math.random() * viewW;
        }
        if (f.x > viewW + 10) {
          f.x = -10;
        } else if (f.x < -10) {
          f.x = viewW + 10;
        }
      }

      ctx.beginPath();
      ctx.arc(f.x, f.y, f.r, 0, Math.PI * 2);
      ctx.fillStyle = "rgba(255, 253, 249, " + f.opacity.toFixed(2) + ")";
      ctx.fill();
    }
  }

  function snowLoop() {
    if (isTabHidden || isReducedMotion) {
      rafId = null;
      return;
    }
    drawSnowFrame(true);
    rafId = window.requestAnimationFrame(snowLoop);
  }

  function startSnow() {
    if (!snowCanvas || !ctx) {
      return;
    }
    resizeSnowCanvas();
    if (isReducedMotion) {
      drawSnowFrame(false);
      return;
    }
    if (rafId === null && !isTabHidden) {
      rafId = window.requestAnimationFrame(snowLoop);
    }
  }

  function stopSnow() {
    if (rafId !== null) {
      window.cancelAnimationFrame(rafId);
      rafId = null;
    }
  }

  // ---------------------------------------------------------------------------
  // 5. Lifecycle: Visibility Pause & Reduced-Motion Adaptation
  // ---------------------------------------------------------------------------
  function startChoreography() {
    clearAllTimers();
    if (isTabHidden || isReducedMotion) {
      return;
    }
    startGreetingRotation();
    // Initial Santa & Snowman passes shortly after page load so visitors see them
    scheduleTimeout(triggerSantaPass, 900);
    scheduleTimeout(triggerSnowmanPass, 1400);
  }

  function handleVisibilityChange() {
    isTabHidden = document.hidden;
    if (isTabHidden) {
      document.body.classList.add("xmas-paused");
      stopSnow();
      clearAllTimers();
    } else {
      document.body.classList.remove("xmas-paused");
      startSnow();
      if (!isReducedMotion) {
        startGreetingRotation();
        scheduleTimeout(triggerSantaPass, 1800);
        scheduleTimeout(triggerSnowmanPass, 2600);
      }
    }
  }

  var resizeTimer = null;
  window.addEventListener("resize", function () {
    if (resizeTimer) {
      window.clearTimeout(resizeTimer);
    }
    resizeTimer = window.setTimeout(resizeSnowCanvas, 120);
  });

  document.addEventListener("visibilitychange", handleVisibilityChange);

  if (reducedMotionQuery && typeof reducedMotionQuery.addEventListener === "function") {
    reducedMotionQuery.addEventListener("change", function (e) {
      isReducedMotion = Boolean(e.matches);
      if (isReducedMotion) {
        stopSnow();
        clearAllTimers();
        if (santaEl) { santaEl.classList.remove("is-flying"); }
        if (snowmanEl) { snowmanEl.classList.remove("is-running", "is-waving"); }
        if (greetingTextEl) {
          greetingTextEl.classList.remove("is-fading");
          greetingTextEl.textContent = GREETINGS[greetingIndex];
        }
        drawSnowFrame(false);
      } else {
        startSnow();
        startChoreography();
      }
    });
  }

  // Initialize cleanly
  startSnow();
  if (greetingTextEl) {
    greetingTextEl.textContent = GREETINGS[0];
  }
  if (!isReducedMotion && !isTabHidden) {
    startChoreography();
  }
})();
