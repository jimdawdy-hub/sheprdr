package linuxclip

import "errors"

// ErrLocalChange reports a local selection that raced a remote write.
var ErrLocalChange = errors.New("graphical clipboard changed before the remote write")

// Change describes an external graphical clipboard update. A revision-only
// notification invalidates pending writes without publishing clipboard data.
type Change struct {
	Text      string
	PlainText bool
}
