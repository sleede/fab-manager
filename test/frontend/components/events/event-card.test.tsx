import { render, screen } from '@testing-library/react';
import { EventCard } from 'components/events/event-card';
import { Event } from 'models/event';

test('the event excerpt displays formatted paragraphs and literal markup as text', () => {
  const event: Event = {
    title: 'Workshop',
    description: '<p>Tools <strong>&amp; parts</strong></p><p>&lt;em&gt;Example&lt;/em&gt;</p>',
    category_id: 1,
    category: { id: 1, slug: 'workshop', name: 'Workshop' },
    start_date: '2026-03-01',
    end_date: '2026-03-01',
    start_time: '10:00',
    end_time: '11:00',
    availability_id: 1,
    nb_total_places: 1,
    nb_free_places: 1,
    amount: 0,
    recurrence: 'none',
    recurrence_end_at: null,
    event_type: 'standard',
    event_image_attributes: null,
    event_files_attributes: []
  };
  render(<EventCard event={event} cardType='md' />);
  const excerpt = screen.getByText(/Example/);
  expect(excerpt.textContent).toBe('Tools & parts\n<em>Example</em>');
  expect(excerpt.childElementCount).toBe(0);
});
