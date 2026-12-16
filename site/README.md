<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# carryseed.com

The website, built with [Docusaurus](https://docusaurus.io/) and published to GitHub Pages by
`.github/workflows/site.yml` when it changes on `main`.

- `src/pages/index.js`: the home page. Its YouTube videos are listed in `src/data/videos.js`.
- `blog/`: blog posts, one Markdown file each (`YYYY-MM-DD-slug.md`); authors in `blog/authors.yml`.
- Docs: not kept here. `scripts/sync-docs.mjs` copies the repository's own documents (`docs/`,
  `KNOWN-ISSUES.md` and others, listed in that script) into `site/docs/` before each build, so
  edit them where they are. `sidebars.js` orders them.
- `static/`: files served as they are (the icon, the diagrams from `tools/gen_diagrams.py`).

```sh
cd site
npm ci
npm start          # http://localhost:3000, reloads on changes
npm run build      # into site/build, failing on a broken link
```
