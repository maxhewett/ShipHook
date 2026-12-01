'use strict';

const search = document.querySelector('.wiki-search');
const input = document.querySelector('#wiki-query');
const results = document.querySelector('#wiki-results');
const count = document.querySelector('#wiki-result-count');
const list = results.querySelector('ul');
let request;

search.hidden = false;
input.addEventListener('input', async () => {
  const query = input.value.trim().toLowerCase();
  if (!query) {
    results.hidden = true;
    list.replaceChildren();
    count.textContent = '';
    return;
  }

  results.hidden = false;
  if (!request) {
    request = fetch('/wiki/search.json').then(response => {
      if (!response.ok) throw new Error('Search index unavailable');
      return response.json();
    }).catch(error => {
      request = undefined;
      throw error;
    });
  }

  try {
    const index = await request;
    if (query !== input.value.trim().toLowerCase()) return;
    const words = query.split(/\s+/);
    const matches = index.map(item => {
      const title = item.title.toLowerCase();
      const guide = item.guide.toLowerCase();
      const text = item.text.toLowerCase();
      const scores = words.map(word => title.includes(word) ? 8 : guide.includes(word) ? 3 : text.includes(word) ? 1 : 0);
      return { item, score: scores.every(Boolean) ? scores.reduce((a, b) => a + b, 0) + (title.includes(query) ? 5 : 0) : 0 };
    }).filter(match => match.score > 0).sort((a, b) => b.score - a.score).slice(0, 8);
    count.textContent = matches.length ? `${matches.length} matching ${matches.length === 1 ? 'section' : 'sections'}` : 'No matching sections';
    list.replaceChildren(...matches.map(({ item }) => {
      const row = document.createElement('li');
      const link = document.createElement('a');
      link.href = item.url;
      link.textContent = item.title;
      row.append(link);
      if (item.guide !== item.title) {
        const guide = document.createElement('small');
        guide.textContent = item.guide;
        row.append(guide);
      }
      return row;
    }));
  } catch {
    if (query !== input.value.trim().toLowerCase()) return;
    count.textContent = 'Search unavailable. Browse the guides below.';
    list.replaceChildren();
  }
});
search.addEventListener('keydown', event => {
  if (event.key === 'Escape') {
    input.value = '';
    input.dispatchEvent(new Event('input'));
    input.focus();
  }
});
results.addEventListener('click', event => {
  if (!event.target.closest('a')) return;
  input.value = '';
  input.dispatchEvent(new Event('input'));
});
