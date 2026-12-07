const fs = require('fs');
const path = require('path');
require('angular/angular');
require('angular-sanitize');

describe('public resource descriptions', () => {
  let injector;

  beforeAll(() => {
    Application.Filters = angular.module('resourceDescriptionTests', ['ngSanitize']);
    require('filters/filters');
    injector = angular.bootstrap(document.createElement('div'), ['resourceDescriptionTests']);
  });

  test.each(['machine', 'space', 'event', 'training'])('%s detail renders rich text through the HTML sanitizer', resource => {
    const template = document.createElement('template');
    const filename = path.resolve('app/frontend/templates', resource + 's', 'show.html');
    template.innerHTML = fs.readFileSync(filename, 'utf8');
    const binding = Array.from(template.content.querySelectorAll('[ng-bind-html]'))
      .find(element => element.getAttribute('ng-bind-html').includes(resource + '.description'));
    const scope = injector.get('$rootScope').$new();
    scope[resource] = { description: '<p data-disallowed="fixture"><strong>Tools &amp; supplies</strong></p>' };

    const view = injector.get('$compile')(binding.cloneNode(false))(scope)[0];
    scope.$digest();
    expect(view.querySelector('p strong').textContent).toBe('Tools & supplies');
    expect(view.querySelector('[data-disallowed]')).toBeNull();
    scope.$destroy();
  });
});
