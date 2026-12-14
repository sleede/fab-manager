'use strict';

Application.Services.factory('CalendarConfig', [() =>
  function (options) {
    // The calendar is divided in slots of 1 hour
    if (options == null) { options = {}; }
    const BASE_SLOT = '01:00:00';

    // The calendar will be initialized positioned under 9:00 AM
    const DEFAULT_CALENDAR_POSITION = '09:00:00';

    // On phones, a week does not fit: show one day at a time (same breakpoint as the public calendar)
    const SMALL_SCREEN = window.innerWidth <= 480;

    const defaultOptions = {
      timezone: Fablab.timezone,
      locale: Fablab.fullcalendar_locale,
      header: {
        left: SMALL_SCREEN ? 'month agendaWeek agendaDay today' : 'month agendaWeek today prev,next',
        center: 'title',
        right: ''
      },
      // On phones, prev/next float at the bottom of the screen, within thumb reach (unless the caller sets its own header)
      footer: SMALL_SCREEN && !options.header ? { center: 'prev,next' } : false,
      firstDay: Fablab.weekStartingDay,
      scrollTime: DEFAULT_CALENDAR_POSITION,
      slotDuration: BASE_SLOT,
      allDayDefault: false,
      minTime: '00:00:00',
      maxTime: '24:00:00',
      height: 'auto',
      buttonIcons: {
        prev: 'left-single-arrow',
        next: 'right-single-arrow'
      },
      slotLabelFormat: 'H:mm',
      views: {
        agendaWeek: {
          timeFormat: 'H:mm'
        },
        agendaDay: {
          timeFormat: 'H:mm',
          // day name and short date, like the week view headers ("mardi 15/12"): same year stripping as FullCalendar
          columnHeaderText (date) {
            return date.format('dddd ') + date.format(date.localeData().longDateFormat('l').replace(/^Y+[^\w\s]*|[^\w\s]*Y+$/g, ''));
          }
        },
        month: {
          timeFormat: 'H(:mm)'
        }
      },

      allDaySlot: false,
      defaultView: SMALL_SCREEN ? 'agendaDay' : 'agendaWeek',
      editable: false,
      // keep the floating prev/next buttons over the calendar: they follow its bottom edge once it scrolls up
      eventAfterAllRender (view) {
        const calendar = view.el.closest('.fc')[0];
        const footer = calendar.querySelector('.fc-footer-toolbar');
        if (!footer || calendar.footerFollowsCalendar) return;
        calendar.footerFollowsCalendar = true;
        const place = () => {
          if (!document.body.contains(calendar)) return document.removeEventListener('scroll', place, true);
          const gap = window.innerHeight - calendar.querySelector('.fc-view-container').getBoundingClientRect().bottom;
          footer.style.bottom = `${Math.max(16, gap + 16)}px`;
        };
        document.addEventListener('scroll', place, { capture: true, passive: true });
        place();
      }
    };

    return Object.assign({}, defaultOptions, options);
  }

]);
