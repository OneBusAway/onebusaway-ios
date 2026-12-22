# Changelog

Changes that matter to apps and packages that depend on OBAKit or OBAKitCore.

## Unreleased

### OBAKitCore source-breaking changes

These model properties changed from `T!` to `T?`. They are `nil` when the server's response doesn't include the referenced object, so code that used them as non-optional needs to unwrap them now:

- `ArrivalDeparture.route`, `.stop` and `.trip`
- `TripDetails.trip`
- `TripStatus.activeTrip` and `.closestStop`
- `TripStopTime.stop`
- `StopArrivals.stop`
- `Trip.route`
- `TripConvertible.trip`

`Bookmark(name:regionIdentifier:arrivalDeparture:destinationStop:dateCreated:)` is now failable. It returns `nil` when the departure's stop can't be resolved.

### OBAKit source-breaking changes

`AlarmBuilderErrors` is gone. `AlarmBuilderDelegate` now receives the error that actually stopped the alarm, such as `PushErrors.authorizationDenied` or an `APIError`.

The unused `Animations` helper is gone, along with its public `AnimationHandler` and `AnimationCompletionCallback` typealiases.
