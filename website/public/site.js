'use strict';

const header = document.querySelector('.site-header');
const sectionLinks = Array.from(header.querySelectorAll('[data-section-nav] a[href^="#"]'), link => ({
  link,
  section: document.getElementById(link.hash.slice(1))
}));
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
const stackedLayout = window.matchMedia('(max-width: 760px)');
const hero = document.querySelector('.hero-surface');
const flow = document.querySelector('.flow');
const steps = Array.from(flow.children);
const revealTargets = document.querySelectorAll('[data-reveal]');
const film = document.getElementById('film-player');
let pendingChapter;

function seekToChapter() {
  if (pendingChapter === undefined) return;
  film.currentTime = pendingChapter;
  pendingChapter = undefined;
}

film.addEventListener('loadedmetadata', seekToChapter);

document.querySelectorAll('[data-film-time]').forEach(chapter => {
  chapter.addEventListener('click', event => {
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    pendingChapter = Number(chapter.dataset.filmTime);
    if (film.readyState >= HTMLMediaElement.HAVE_METADATA) seekToChapter();
    film.scrollIntoView({block: 'nearest'});
    film.play().catch(() => film.focus({preventScroll: true}));
  });
});

function clampProgress(value) {
  return Math.max(0, Math.min(1, value));
}

function updateScrollMotion() {
  const viewport = window.innerHeight;
  const pageProgress = clampProgress(window.scrollY / Math.max(1, document.documentElement.scrollHeight - viewport));
  const heroProgress = clampProgress(window.scrollY / hero.offsetHeight);
  const stepTops = steps.map(step => step.getBoundingClientRect().top);
  const routeProgress = clampProgress((viewport * .86 - stepTops[0]) / (viewport * .48));

  header.style.setProperty('--reading-progress', pageProgress);
  hero.style.setProperty('--chart-offset', (heroProgress * 50).toFixed(1) + 'px');
  hero.style.setProperty('--preview-offset', (heroProgress * -28).toFixed(1) + 'px');

  for (let index = 0; index < steps.length - 1; index++) {
    const progress = stackedLayout.matches
      ? (viewport * .73 - stepTops[index]) / (stepTops[index + 1] - stepTops[index])
      : routeProgress * (steps.length - 1) - index;
    steps[index].style.setProperty('--route-progress', (clampProgress(progress) * 100).toFixed(1) + '%');
  }
}

let updateScheduled = false;
function updatePageScroll() {
  const readingLine = header.getBoundingClientRect().bottom + 26;
  for (const {link, section} of sectionLinks) {
    const bounds = section.getBoundingClientRect();
    if (bounds.top <= readingLine && bounds.bottom > readingLine) {
      link.setAttribute('aria-current', 'location');
    } else {
      link.removeAttribute('aria-current');
    }
  }
  if (!reducedMotion.matches) updateScrollMotion();
  updateScheduled = false;
}

function scheduleSectionUpdate() {
  if (updateScheduled) return;
  updateScheduled = true;
  window.requestAnimationFrame(updatePageScroll);
}

updatePageScroll();
window.addEventListener('scroll', scheduleSectionUpdate, {passive: true});
window.addEventListener('resize', scheduleSectionUpdate);
window.addEventListener('load', scheduleSectionUpdate, {once: true});

reducedMotion.addEventListener('change', () => {
  if (reducedMotion.matches) {
    steps.forEach(step => step.style.removeProperty('--route-progress'));
    revealTargets.forEach(target => target.getAnimations().forEach(animation => animation.cancel()));
  }
  scheduleSectionUpdate();
});

if ('IntersectionObserver' in window && 'animate' in Element.prototype) {
  const revealStyles = {
    preview: {offset: 44, opacity: .32, scale: .96, duration: 740},
    heading: {offset: 24, opacity: .6, scale: 1, duration: 560},
    step: {offset: 19, opacity: .58, scale: 1, duration: 520},
    row: {offset: 16, opacity: .66, scale: 1, duration: 480}
  };
  const revealObserver = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      revealObserver.unobserve(entry.target);
      if (reducedMotion.matches) continue;
      const {offset, opacity, scale, duration} = revealStyles[entry.target.dataset.reveal || 'row'];
      entry.target.animate([
        {opacity, transform: `translateY(${offset}px) scale(${scale})`},
        {opacity: 1, transform: 'translateY(0)'}
      ], {duration, easing: 'cubic-bezier(.18,.65,.28,1)'});
    }
  }, {threshold: .15});
  revealTargets.forEach(element => revealObserver.observe(element));
}
