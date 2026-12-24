import http.Request
import http.Response
import Duration
import Instant

## The effects an outbound client needs, as `Bucket` in rook-s3 and `Mail` in
## rook-mail take them:
##
## ```roc
## io = Io.{
##     send!: |request| Http.send!(request).map_err(|_| Transport),
##     sleep!: |pause| Sleep.millis!(pause.to_millis().to_u64_try() ?? 0),
##     now!: || Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch()),
## }
## ```
##
## `send!` must return a redirect as a response, not follow it.
Io := {
	send! : Request => Try(Response, [Transport]),
	sleep! : Duration => {},
	now! : () => Instant,
}
