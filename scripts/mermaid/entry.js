// What build.sh bundles into Silica/Resources/mermaid-sequence.min.js: Mermaid with
// only its sequence diagrams, behind the one function SequenceDiagram.swift calls.
import mermaid from '@mermaid-js/mermaid-base';
import { sequence } from '@mermaid-js/diagram-sequence';

mermaid.initialize({
  startOnLoad: false,
  // No links or images in the drawing.
  securityLevel: 'stricter',
  // The one theme whose every color is a CSS variable the preview can set, for light
  // and dark. The keys added to `secure` can't be changed by a diagram's front matter
  // or directives, which would leave colors that only suit one of the two.
  theme: 'base',
  secure: ['theme', 'themeVariables', 'look', 'darkMode', 'fontFamily', 'fontSize'],
});
mermaid.registerPlugins([sequence]);

/**
 * Draws `text` into the object it returns: `svg` and its natural `width` in px, or
 * neither if the text isn't a valid sequence diagram. Mermaid draws asynchronously, but
 * only to load its own parts. They are all in this file, so JavaScriptCore has filled
 * the object in by the time the call returns to Swift.
 */
globalThis.drawSequenceDiagram = (text) => {
  const drawing = {};
  // Without an id: ids would have to be kept apart from the page's heading anchors.
  mermaid.render(undefined, text).then(
    ({ svg, width }) => Object.assign(drawing, { svg, width }),
    () => {},
  );
  return drawing;
};
