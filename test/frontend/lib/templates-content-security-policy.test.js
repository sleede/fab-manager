const fs = require('fs');
const path = require('path');

const root = path.resolve('app/frontend/templates');

const templateFiles = dir => fs.readdirSync(dir, { withFileTypes: true }).flatMap(entry => {
  const file = path.join(dir, entry.name);
  if (entry.isDirectory()) return templateFiles(file);
  return file.endsWith('.html') ? [file] : [];
});

// Inline Angular templates are script text, so they are parsed separately.
const elements = html => {
  const template = document.createElement('template');
  template.innerHTML = html;
  return Array.from(template.content.querySelectorAll('*')).flatMap(element => {
    if (element.matches('script[type="text/ng-template"]')) return [element, ...elements(element.textContent)];
    return [element];
  });
};

describe('Angular templates under the content security policy', () => {
  test('declare no attribute that the browser compiles into an inline event handler', () => {
    // HTML attribute names are case-insensitive: onError="..." is an onerror handler, not a component binding.
    const probe = document.createElement('div');
    const files = templateFiles(root);
    const handlers = files.flatMap(file => elements(fs.readFileSync(file, 'utf8')).flatMap(element => Array.from(element.attributes)
      .filter(attribute => attribute.name.startsWith('on') && attribute.name in probe)
      .map(attribute => `${path.relative(root, file)} <${element.localName} ${attribute.name}>`)));

    expect(files.length).toBeGreaterThan(100);
    expect(handlers).toEqual([]);
  });
});
