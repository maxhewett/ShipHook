'use strict';

(() => {
  const root = document.documentElement;
  const key = 'shiphook-wiki-theme';
  const choices = ['system', 'light', 'dark'];

  function apply(theme) {
    if (theme === 'system') delete root.dataset.theme;
    else root.dataset.theme = theme;
  }

  try {
    const saved = localStorage.getItem(key);
    if (choices.includes(saved)) apply(saved);
  } catch {}

  document.addEventListener('DOMContentLoaded', () => {
    const picker = document.querySelector('#wiki-theme');
    picker.value = root.dataset.theme || 'system';
    picker.closest('.wiki-appearance').hidden = false;
    picker.addEventListener('change', () => {
      apply(picker.value);
      try { localStorage.setItem(key, picker.value); } catch {}
    });
  });
})();
