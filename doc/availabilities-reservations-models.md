# Availabilities-reservations data models

## Machines

ONE Availability may have:
- MANY MachinesAvailability (=> MANY Machines)
- MANY Slot: the Availability is cut in smaller slots

ONE Slot may have:
- ONE Availability: a Slot is a slice of ONE Availability
- MANY SlotsReservation: ONE SlotsReservation per (User + Machine + Slot)
  - Bob reserved a 3D printer from 8am to 9am in Availability 1 (=> ONE SlotsReservation)
  - John reserved a Laser cutter from 8am to 9am in Availability 1 (=> ONE SlotsReservation)

ONE SlotsReservation have:
- ONE Slot
- ONE Reservation

ONE Reservation may have:
- MANY SlotsReservation (one per reserved slot, for the associated Machine)
- ONE User
- ONE Machine
- NO Ticket

## Spaces

ONE Availability may have:
- ONE SpacesAvailability (=> ONE Space)
- MANY Slot: the Availability is cut in smaller slots

ONE Slot may have:
- ONE Availability: a Slot is a slice of ONE Availability
- MANY SlotsReservation: ONE SlotsReservation per (User + Slot)
    - Bob reserved from 8am to 9am (=> ONE SlotsReservation)
    - John reserved from 8am to 9am (=> ONE SlotsReservation)

ONE SlotsReservation have:
- ONE Slot
- ONE Reservation

ONE Reservation may have:
- MANY SlotsReservation (one per reserved slot, for the associated Space)
- ONE User
- ONE Space
- NO Ticket

## Trainings

ONE Availability may have:
- ONE TrainingsAvailability (=> ONE Training)
- ONE Slot: the Availability isn't cut into smaller slots

ONE Slot may have:
- ONE Availability: a Slot as long as the Availability
- MANY SlotsReservation: ONE SlotsReservation per User
  - Bob reserved (=> ONE SlotsReservation)
  - John reserved (=> ONE SlotsReservation)

ONE SlotsReservation have:
- ONE Slot
- ONE Reservation

ONE Reservation have:
- ONE SlotsReservation
- ONE User
- ONE Training
- NO Tickets

## Events

ONE Availability may have:
- ONE Event (from Event.availability_id)
- ONE Slot: the Availability isn't cut into smaller slots

ONE Slot may have:
- ONE Availability: a Slot as long as the Availability
- MANY SlotsReservation: ONE SlotsReservation per User
  - Bob reserved (=> ONE SlotsReservation)
  - John reserved (=> ONE SlotsReservation)

ONE SlotsReservation have:
- ONE Slot
- ONE Reservation

ONE Reservation may have:
- ONE SlotsReservation
- ONE User
- ONE Training
- MANY Tickets (once per extra booked special price)

## Public reservation calendar subscriptions

The subscription links in the admin calendar open a public schedule for machines, spaces, trainings or events. Calendar clients can refresh these links without a Fab-manager login. Entries show the resource or event title, scheduled times and booking status. Event entries also show the total number of booked places across active reservations. Use public-facing names for resources and events because subscribers can see these labels.

An external calendar may keep an older copy containing member names until its next refresh. Fab-manager cannot erase a copy already downloaded by another application. After upgrading, purge any existing responses for `/ical/reservations/*` in a separately configured caching proxy and refresh the subscriptions to retrieve the updated feeds.

Calendar entries use persistent booking or session identifiers. The upgrade changes the identifiers of existing entries once. Subscribed clients may briefly show duplicates or retain an old entry until their next full refresh. If a client keeps both versions after refreshing, remove the old subscription from that client and add the same subscription URL again. Historical copies imported as separate files remain under the client's control.
