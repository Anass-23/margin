import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import lucode from 'lucode-starlight';
import remarkMath from 'remark-math';
import rehypeKatex from 'rehype-katex';

/** Minimal remark plugin turning ```mermaid fences into client-rendered Mermaid containers. */
function remarkMermaidBlocks() {
  return (tree) => {
    const visit = (node) => {
      if (!node || typeof node !== 'object') return;
      if (Array.isArray(node.children)) {
        for (let i = 0; i < node.children.length; i++) {
          const child = node.children[i];
          if (child.type === 'code' && child.lang === 'mermaid') {
            const escaped = String(child.value || '')
              .replace(/&/g, '&amp;')
              .replace(/</g, '&lt;')
              .replace(/>/g, '&gt;');
            node.children[i] = {
              type: 'html',
              value: `<div class="m-mermaid-wrap"><div class="m-mermaid-bar"><span class="m-mermaid-label">Architecture Diagram</span><button type="button" class="m-mermaid-expand">Expand ⤢</button></div><div class="m-mermaid-canvas"><pre class="mermaid">${escaped}</pre></div></div>`,
            };
          } else {
            visit(child);
          }
        }
      }
    };
    visit(tree);
  };
}

export default defineConfig({
  site: 'https://anass-23.github.io',
  base: '/margin',
  outDir: '../build/docs',
  markdown: {
    remarkPlugins: [remarkMermaidBlocks, remarkMath],
    rehypePlugins: [rehypeKatex],
  },
  integrations: [
    starlight({
      title: 'Margin',
      description: 'Technical documentation for Margin, a native Apple Silicon local meeting notebook.',
      favicon: '/margin-mark.svg',
      logo: {
        light: './src/assets/margin-lockup.svg',
        dark: './src/assets/margin-lockup-white.svg',
        replacesTitle: true,
      },
      social: [
        {
          icon: 'github',
          label: 'GitHub',
          href: 'https://github.com/Anass-23/margin',
        },
      ],
      head: [
        {
          tag: 'script',
          content: `
            (() => {
              window.StarlightThemeProvider = window.StarlightThemeProvider || { updatePickers() {} };
              const stored = typeof localStorage !== 'undefined' && localStorage.getItem('starlight-theme');
              const theme = stored === 'light' || stored === 'dark'
                ? stored
                : (window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark');
              document.documentElement.dataset.theme = theme;
            })();
          `,
        },
        {
          tag: 'script',
          attrs: { type: 'module' },
          content: `
            import mermaid from 'https://cdn.jsdelivr.net/npm/mermaid@11/dist/mermaid.esm.min.mjs';

            const getMermaidConfig = (isDark) => ({
              startOnLoad: false,
              theme: 'base',
              securityLevel: 'loose',
              fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Text", Inter, sans-serif',
              flowchart: {
                useMaxWidth: false,
                htmlLabels: true,
                curve: 'basis',
                nodeSpacing: 34,
                rankSpacing: 44,
                padding: 14,
              },
              sequence: {
                useMaxWidth: false,
                actorMargin: 28,
                width: 145,
                messageMargin: 32,
                boxMargin: 8,
                noteMargin: 8,
              },
              themeVariables: isDark
                ? {
                    darkMode: true,
                    background: '#111113',
                    fontSize: '14px',
                    primaryColor: '#1e1e22',
                    primaryTextColor: '#fafafa',
                    primaryBorderColor: '#3f3f46',
                    secondaryColor: '#18181b',
                    secondaryTextColor: '#e4e4e7',
                    secondaryBorderColor: '#ca8a04',
                    tertiaryColor: '#161618',
                    tertiaryBorderColor: '#27272a',
                    lineColor: '#a1a1aa',
                    textColor: '#f4f4f5',
                    mainBkg: '#1e1e22',
                    nodeBorder: '#52525b',
                    clusterBkg: '#141416',
                    clusterBorder: '#3f3f46',
                    edgeLabelBackground: '#18181b',
                    actorBkg: '#1e1e22',
                    actorBorder: '#facc15',
                    actorTextColor: '#fafafa',
                    actorLineColor: '#52525b',
                    signalColor: '#e4e4e7',
                    signalTextColor: '#fafafa',
                    labelBoxBkgColor: '#18181b',
                    labelBoxBorderColor: '#3f3f46',
                    labelTextColor: '#fafafa',
                    loopTextColor: '#facc15',
                  }
                : {
                    darkMode: false,
                    background: '#ffffff',
                    fontSize: '14px',
                    primaryColor: '#fafafa',
                    primaryTextColor: '#18181b',
                    primaryBorderColor: '#d4d4d8',
                    secondaryColor: '#f4f4f5',
                    secondaryTextColor: '#18181b',
                    secondaryBorderColor: '#ca8a04',
                    tertiaryColor: '#f9fafb',
                    tertiaryBorderColor: '#e4e4e7',
                    lineColor: '#52525b',
                    textColor: '#18181b',
                    mainBkg: '#ffffff',
                    nodeBorder: '#d4d4d8',
                    clusterBkg: '#fafaf9',
                    clusterBorder: '#e4e4e7',
                    edgeLabelBackground: '#ffffff',
                    actorBkg: '#ffffff',
                    actorBorder: '#ca8a04',
                    actorTextColor: '#18181b',
                    actorLineColor: '#a1a1aa',
                    signalColor: '#27272a',
                    signalTextColor: '#18181b',
                    labelBoxBkgColor: '#fafaf9',
                    labelBoxBorderColor: '#e4e4e7',
                    labelTextColor: '#18181b',
                    loopTextColor: '#a16207',
                  },
            });

            function ensureLightbox() {
              let overlay = document.getElementById('m-mermaid-modal');
              if (overlay) return overlay;
              overlay = document.createElement('div');
              overlay.id = 'm-mermaid-modal';
              overlay.className = 'm-mermaid-modal';
              overlay.innerHTML = '<div class="m-mermaid-modal-inner"><button type="button" class="m-mermaid-modal-close" aria-label="Close">Close (Esc)</button><div class="m-mermaid-modal-body"></div></div>';
              overlay.addEventListener('click', (e) => {
                if (e.target === overlay || e.target.closest('.m-mermaid-modal-close')) {
                  overlay.classList.remove('open');
                }
              });
              document.addEventListener('keydown', (e) => {
                if (e.key === 'Escape') overlay.classList.remove('open');
              });
              document.body.appendChild(overlay);
              return overlay;
            }

            let lastRenderedTheme = null;
            let renderBusy = false;
            let renderPending = false;

            async function renderMermaids(force = false) {
              const nodes = Array.from(document.querySelectorAll('.m-mermaid-wrap pre.mermaid'));
              if (!nodes.length) return;
              const isDark = document.documentElement.dataset.theme === 'dark';
              if (!force && lastRenderedTheme === isDark) return;
              if (renderBusy) {
                renderPending = true;
                return;
              }
              renderBusy = true;
              lastRenderedTheme = isDark;
              try {
                mermaid.initialize(getMermaidConfig(isDark));

                for (const el of nodes) {
                  if (!el.dataset.mermaidSrc) {
                    el.dataset.mermaidSrc = el.textContent || '';
                  }
                  el.removeAttribute('data-processed');
                  el.textContent = el.dataset.mermaidSrc;
                }
                await mermaid.run({ nodes });

                // Size every SVG to its true 1:1 natural viewBox width (capped at 100% container width)
                // so narrow diagrams never stretch into giant text and wide ones shrink smoothly.
                document.querySelectorAll('.m-mermaid-wrap').forEach((wrap) => {
                  const svg = wrap.querySelector('svg');
                  if (svg) {
                    const vb = svg.viewBox && svg.viewBox.baseVal;
                    if (vb && vb.width > 0 && vb.height > 0) {
                      svg.removeAttribute('width');
                      svg.removeAttribute('height');
                      svg.style.width = Math.round(vb.width) + 'px';
                      svg.style.maxWidth = '100%';
                      svg.style.height = 'auto';
                    }
                  }
                  const btn = wrap.querySelector('.m-mermaid-expand');
                  if (btn && !btn.dataset.bound) {
                    btn.dataset.bound = '1';
                    btn.addEventListener('click', () => {
                      const currentSvg = wrap.querySelector('svg');
                      if (!currentSvg) return;
                      const modal = ensureLightbox();
                      const body = modal.querySelector('.m-mermaid-modal-body');
                      body.innerHTML = '';
                      const clone = currentSvg.cloneNode(true);
                      const vb = currentSvg.viewBox && currentSvg.viewBox.baseVal;
                      clone.removeAttribute('width');
                      clone.removeAttribute('height');
                      if (vb && vb.width > 0) {
                        clone.style.width = Math.min(Math.round(vb.width * 1.25), 1280) + 'px';
                      } else {
                        clone.style.width = '100%';
                      }
                      clone.style.maxWidth = '100%';
                      clone.style.maxHeight = '78vh';
                      clone.style.height = 'auto';
                      body.appendChild(clone);
                      modal.classList.add('open');
                    });
                  }
                });
              } catch (err) {
                console.warn('Mermaid render skipped:', err);
              } finally {
                renderBusy = false;
                if (renderPending) {
                  renderPending = false;
                  renderMermaids(false);
                }
              }
            }

            const boot = () => {
              renderMermaids(true);
              const obs = new MutationObserver(() => renderMermaids(false));
              obs.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });
            };

            if (document.readyState === 'loading') {
              document.addEventListener('DOMContentLoaded', boot);
            } else {
              boot();
            }
          `,
        },
      ],
      plugins: [
        lucode({
          navLinks: [
            { label: 'Architecture', link: '/architecture/overview/' },
            { label: 'Audio Lab', link: '/audio-lab/' },
            { label: 'Notebooks', link: '/notebooks/01-audio-capture-dsp-and-formats/' },
            { label: 'Development', link: '/development/building-and-packaging/' },
          ],
          footerText:
            'Margin · Native Apple Silicon Meeting Notebook (Swift 6, macOS 15+). Built with [Astro Starlight](https://starlight.astro.build) and [Lucode](https://github.com/lucas-labs/lucode-starlight-theme).',
        }),
      ],
      customCss: ['./src/styles/custom.css'],
      sidebar: [
        {
          label: 'Architecture',
          items: [
            { label: 'System Overview', slug: 'architecture/overview' },
            { label: 'Real-Time Audio', slug: 'architecture/realtime-audio' },
            { label: 'Whisper & VAD', slug: 'architecture/whisper-and-vad' },
            { label: 'Local LLM & Ollama', slug: 'architecture/local-llm-ollama' },
          ],
        },
        {
          label: 'Interactive Labs',
          items: [
            { label: 'Audio Lab', slug: 'audio-lab', badge: { text: 'A/B', variant: 'caution' } },
            { label: '01 · Audio & CAF Lab', slug: 'notebooks/01-audio-capture-dsp-and-formats' },
            { label: '02 · Whisper & VAD Lab', slug: 'notebooks/02-spectrograms-vad-and-whisper' },
          ],
        },
        {
          label: 'Development',
          items: [
            { label: 'Build & Packaging', slug: 'development/building-and-packaging' },
            { label: 'Testing & TSan', slug: 'development/testing-and-tsan' },
            { label: 'References', slug: 'references' },
          ],
        },
      ],
    }),
  ],
});
