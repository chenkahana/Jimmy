# Apple Podcasts history fixtures

`Podcasts Playstate.csv` has the shape of the file Apple's Data & Privacy export
(privacy.apple.com → Apple Media Services information) puts in
`Apple_Media_Services/Stores Activity/Apple TV and Podcast Information/`: Apple's column
headers, `\r\n` line ends, ISO 8601 times with milliseconds and a `Z`, `Yes`/`No`/blank flags,
and numbers written as `0.0` and `1.0`.

The two `adversariallearning.libsyn.com` rows are from a published export; `47d0cf4b…` is the
`<guid>` of that feed's "Episode One: A New Hope". The `example.com` rows are made up to cover an
in-progress episode, a manual mark, a quoted URL with a comma, an untouched episode and an
unreadable row.
