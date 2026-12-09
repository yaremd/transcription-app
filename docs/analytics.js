/* sealformac.com — website measurement, shared by every page.
 *
 * The APP ships no telemetry of any kind and that does not change; this file
 * measures the marketing site only, so we can tell which pages bring people in
 * and which of them lead to a download.
 *
 * Configured against PostHog's defaults:
 *   persistence: 'memory'              no cookies or localStorage, so no consent
 *                                      banner is required — nothing is stored
 *   person_profiles: 'identified_only' events stay anonymous
 *   autocapture: false                 only the events listed below
 *   session_recording masked           replays never capture typed or on-page text
 *
 * The project is on PostHog's US cloud, so the host is us.i.posthog.com — an EU
 * host with a US project silently accepts nothing. The key is a write-only
 * ingest token, meant to sit in public client-side JS; it cannot read anything
 * back. Empty here means the snippet never loads and no page makes a
 * third-party request at all.
 *
 * Events (all carry `page`, the path they happened on):
 *   $pageview / $pageleave   automatic; include referrer, UTM tags, time on page
 *   download_clicked         { placement }   any link to the DMG, on any page
 *   outbound_clicked         { href }        links off the site (GitHub source…)
 *   cta_clicked              { to, placement } buttons that move between pages
 *   faq_opened               { question }
 *   scroll_depth             { depth: 25|50|75|100 }, once each per page view
 *   page_not_found           { path, referrer }  from the 404 page
 *   email_subscribed         sent by the homepage's signup form
 */
(function () {
  var POSTHOG_KEY = 'phc_pPYegpi2Ey8LChGz5heDdNjWuRE24jaRExtZrTVhNrwa';
  var POSTHOG_HOST = 'https://us.i.posthog.com';

  // With 'memory' persistence every page load is a new anonymous visitor, so
  // PostHog's "unique users" equals page views and a visitor who reads the
  // Granola page and then downloads from the homepage shows up as two people.
  // PostHog's cookieless mode fixes that without cookies (a daily server-side
  // hash). Turn it on ONLY after enabling "Cookieless server hash mode" in the
  // PostHog project settings, otherwise events are dropped.
  var COOKIELESS = false;

  var page = location.pathname;

  if (POSTHOG_KEY) {
    !function(t,e){var o,n,p,r;e.__SV||(window.posthog=e,e._i=[],e.init=function(i,s,a){function g(t,e){var o=e.split(".");2==o.length&&(t=t[o[0]],e=o[1]),t[e]=function(){t.push([e].concat(Array.prototype.slice.call(arguments,0)))}}(p=t.createElement("script")).type="text/javascript",p.async=!0,p.src=s.api_host+"/static/array.js",(r=t.getElementsByTagName("script")[0]).parentNode.insertBefore(p,r);var u=e;for(void 0!==a?u=e[a]=[]:a="posthog",u.people=u.people||[],u.toString=function(t){var e="posthog";return"posthog"!==a&&(e+="."+a),t||(e+=" (stub)"),e},u.people.toString=function(){return u.toString(1)+".people (stub)"},o="capture identify alias people.set people.set_once set_config register register_once unregister opt_out_capturing has_opted_out_capturing opt_in_capturing reset isFeatureEnabled onFeatureFlags getFeatureFlag getFeatureFlagPayload reloadFeatureFlags group updateEarlyAccessFeatureEnrollment getEarlyAccessFeatures getActiveMatchingSurveys getSurveys getNextSurveyStep onSessionId".split(" "),n=0;n<o.length;n++)g(u,o[n]);e._i.push([i,s,a])},e.__SV=1)}(document,window.posthog||[]);

    var config = {
      api_host: POSTHOG_HOST,
      persistence: 'memory',
      person_profiles: 'identified_only',
      autocapture: false,
      // We run no surveys; one fewer third-party request on a site whose
      // argument is that it makes almost none.
      disable_surveys: true,
      capture_pageview: true,
      capture_pageleave: true,
      session_recording: { maskAllInputs: true, maskTextSelectors: '*' }
    };
    if (COOKIELESS) config.cookieless_mode = 'always';
    posthog.init(POSTHOG_KEY, config);
  }

  function track(event, props) {
    if (!window.posthog || !POSTHOG_KEY) return;
    props = props || {};
    props.page = page;
    posthog.capture(event, props);
  }
  window.sealTrack = track;

  // Where on the page a link sits. An explicit data-placement wins; otherwise
  // the landmark it lives in. Kept coarse on purpose: enough to compare the
  // nav button against the end-of-article button, no more.
  function placementOf(el) {
    var p = el.getAttribute('data-placement');
    if (p) return p;
    if (el.closest('header')) return 'nav';
    if (el.closest('footer')) return 'footer';
    if (el.closest('.endcta, .closing')) return 'end-cta';
    if (el.closest('.hero')) return 'hero';
    return 'body';
  }

  var DMG = 'releases/latest/download';

  // One delegated listener covers every page, including links added later.
  // Clicks are only reported — never intercepted, never delayed.
  document.addEventListener('click', function (e) {
    var a = e.target.closest && e.target.closest('a[href]');
    if (!a) return;
    var href = a.getAttribute('href');
    if (href.indexOf(DMG) !== -1) {
      track('download_clicked', { platform: 'macos', placement: placementOf(a) });
    } else if (/^https?:\/\//.test(href) && a.hostname !== location.hostname) {
      track('outbound_clicked', { href: a.href, placement: placementOf(a) });
    } else if (a.classList.contains('btn') || a.classList.contains('m-link') || a.closest('.related, .endcta')) {
      track('cta_clicked', { to: a.pathname + a.hash, placement: placementOf(a) });
    }
  }, true);

  document.addEventListener('toggle', function (e) {
    var d = e.target;
    if (d.tagName !== 'DETAILS' || !d.open) return;
    var s = d.querySelector('summary');
    track('faq_opened', { question: s ? s.textContent.trim().slice(0, 120) : '' });
  }, true);

  // How far people actually read — the question for 2,000-word landing pages.
  var marks = [25, 50, 75, 100], sent = {}, ticking = false;
  function depth() {
    ticking = false;
    var doc = document.documentElement;
    var max = doc.scrollHeight - window.innerHeight;
    var pct = max <= 0 ? 100 : (window.scrollY / max) * 100;
    marks.forEach(function (m) {
      if (pct >= m - 2 && !sent[m]) { sent[m] = true; track('scroll_depth', { depth: m }); }
    });
  }
  window.addEventListener('scroll', function () {
    if (!ticking) { ticking = true; requestAnimationFrame(depth); }
  }, { passive: true });

  if (document.querySelector('meta[name="robots"][content*="noindex"]') && /not found/i.test(document.title)) {
    track('page_not_found', { path: location.pathname + location.search, referrer: document.referrer });
  }
}());
