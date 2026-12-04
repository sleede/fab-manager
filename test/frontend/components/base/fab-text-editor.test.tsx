import { render } from '@testing-library/react';
import FabTextEditor from 'components/base/text-editor/fab-text-editor';

describe('FabTextEditor', () => {
  const address = 'https://player.example.test/embed/fixture';

  test('a former video player, kept as a link by the server, stays editable as a link', () => {
    const content = `<div><a href="${address}" target="_blank" rel="noopener noreferrer">${address}</a></div>`;
    const { container } = render(<FabTextEditor content={content} onChange={jest.fn()} link />);
    const link = container.querySelector('.ProseMirror a');
    expect(link.getAttribute('href')).toBe(address);
    expect(link.textContent).toBe(address);
  });

  test('embedded players are only loaded by editors which enable videos', () => {
    const content = `<p>Text</p><iframe src="${address}"></iframe>`;
    const { container: text } = render(<FabTextEditor content={content} onChange={jest.fn()} link />);
    expect(text.querySelector('.ProseMirror iframe')).toBeNull();
    const { container: video } = render(<FabTextEditor content={content} onChange={jest.fn()} link video />);
    expect(video.querySelector('.ProseMirror iframe').getAttribute('src')).toBe(address);
  });
});
