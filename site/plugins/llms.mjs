// SPDX-License-Identifier: GPL-3.0-or-later
// Writes what a language model reads best into the built site (https://llmstxt.org):
//   /llms.txt       what the site is and its pages, in the sidebar's order, as links to
//   /<page>.md      each doc and blog post as plain Markdown (a page's URL with .md added), and
//   /llms-full.txt  every doc in one file.
// The top of llms.txt is the file named by the `intro` option. Links between pages become
// links to their .md versions; site links become full URLs.
import fs from 'node:fs';
import path from 'node:path';

const mdPath = (permalink) => (permalink.endsWith('/') ? `${permalink}index.md` : `${permalink}.md`);
const norm = (p) => p.replace(/\/+$/, '') || '/';

// A page with no description of its own: the first sentence of its first paragraph (Docusaurus's
// own stops at the end of the first line, often mid-sentence).
function firstSentence(file) {
  const text = fs.readFileSync(file, 'utf8').replace(/^---\n[\s\S]*?\n---\n/, '').replace(/<!--[\s\S]*?-->/g, '');
  for (const para of text.split(/\n\s*\n/)) {
    const t = para.trim();
    if (!t || /^(#|!\[|```|<|import |\||>|- |\d+\. )/.test(t)) continue;
    const plain = t.replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1').replace(/[*_`]/g, '').replace(/\s+/g, ' ');
    const m = plain.match(/^.*?[.!?](?=\s|$)/);
    const s = m ? m[0] : plain;
    return s.length > 240 ? `${s.slice(0, 237)}...` : s;
  }
  return '';
}

export default function llms(context, options) {
  const { siteDir, siteConfig } = context;
  const site = siteConfig.url.replace(/\/$/, '');
  let pages = [];  // { title, description, permalink, source, kind, section }

  function body(page, byPermalink, bySource) {
    let text = fs.readFileSync(page.source, 'utf8');
    text = text.replace(/^---\n[\s\S]*?\n---\n/, '').replace(/^<!--[\s\S]*?-->\n/, '').trim();
    // Links outside fenced code.
    const parts = text.split(/(^```[\s\S]*?^```)/m);
    for (let i = 0; i < parts.length; i += 2) {
      parts[i] = parts[i].replace(/(\]\()([^)\s]+)(\))/g, (all, open, target, close) => {
        if (/^([a-z]+:|#)/i.test(target)) return all;
        const [file, frag] = target.split('#');
        const hash = frag ? `#${frag}` : '';
        let to;
        if (file.startsWith('/')) {
          const doc = byPermalink.get(norm(file));
          to = doc ? site + mdPath(doc.permalink) : site + file;
        } else {
          const doc = bySource.get(path.resolve(path.dirname(page.source), file));
          if (!doc) return all;
          to = site + mdPath(doc.permalink);
        }
        return `${open}${to}${hash}${close}`;
      });
    }
    text = parts.join('');
    const head = /^# /.test(text) ? '' : `# ${page.title}\n\n`;
    const about = page.description ? `> ${page.description}\n\n` : '';
    return `${head}${about}Web page: ${site}${page.permalink}\n\n${text}\n`;
  }

  return {
    name: 'llms',
    async allContentLoaded({ allContent }) {
      pages = [];
      const docsPlugin = allContent['docusaurus-plugin-content-docs']?.default;
      const version = docsPlugin?.loadedVersions?.[0];
      if (version) {
        const docs = new Map(version.docs.filter((d) => !d.draft && !d.unlisted).map((d) => [d.id, d]));
        const add = (id, section) => {
          const d = docs.get(id);
          if (!d) return;
          docs.delete(id);
          const source = d.source.replace(/^@site/, siteDir);
          pages.push({ title: d.title, permalink: d.permalink, source, kind: 'doc', section,
            description: d.frontMatter?.description ?? firstSentence(source) });
        };
        const walk = (items, section) => {
          for (const item of items) {
            if (item.type === 'doc' || item.type === 'ref') add(item.id, section);
            else if (item.type === 'category') {
              if (item.link?.type === 'doc') add(item.link.id, item.label);
              walk(item.items, item.label);
            }
          }
        };
        for (const items of Object.values(version.sidebars)) walk(items, 'Docs');
        for (const id of [...docs.keys()]) add(id, 'Docs');
      }
      const blog = allContent['docusaurus-plugin-content-blog']?.default;
      for (const post of blog?.blogPosts ?? []) {
        const m = post.metadata;
        if (m.unlisted || m.frontMatter?.draft) continue;
        const source = m.source.replace(/^@site/, siteDir);
        pages.push({ title: m.title, permalink: m.permalink, source, kind: 'blog', section: 'Optional',
          description: m.frontMatter?.description ?? firstSentence(source) });
      }
    },
    async postBuild({ outDir }) {
      const byPermalink = new Map(pages.map((p) => [norm(p.permalink), p]));
      const bySource = new Map(pages.map((p) => [p.source, p]));
      const full = [];
      for (const page of pages) {
        const text = body(page, byPermalink, bySource);
        const file = path.join(outDir, mdPath(page.permalink));
        fs.mkdirSync(path.dirname(file), { recursive: true });
        fs.writeFileSync(file, text);
        if (page.kind === 'doc') full.push(text.trim());
      }
      const sections = new Map();
      for (const page of pages) {
        if (!sections.has(page.section)) sections.set(page.section, []);
        const about = page.description ? `: ${page.description}` : '';
        sections.get(page.section).push(`- [${page.title}](${site}${mdPath(page.permalink)})${about}`);
      }
      // Optional (the blog) goes last: llms.txt readers may leave it out.
      const order = [...sections.keys()].filter((s) => s !== 'Optional');
      if (sections.has('Optional')) order.push('Optional');
      const intro = fs.readFileSync(path.join(siteDir, options.intro), 'utf8').replace(/^<!--[\s\S]*?-->\n/, '').trim();
      const list = order.map((s) => `## ${s}\n\n${sections.get(s).join('\n')}`).join('\n\n');
      fs.writeFileSync(path.join(outDir, 'llms.txt'), `${intro}\n\n${list}\n`);
      fs.writeFileSync(path.join(outDir, 'llms-full.txt'),
        `${intro.split('\n')[0]}\n\nEvery page of the docs at ${site}/docs/, in order.\n\n---\n\n${full.join('\n\n---\n\n')}\n`);
    },
  };
}
