package linuxclip

import "errors"

// ErrLocalChange reports a local selection that raced a remote write.
var ErrLocalChange = errors.New("graphical clipboard changed before the remote write")

// Change describes an external graphical clipboard update. Each selection
// starts with a revision-only notification. If the current selection resolves
// to plain text, its text follows before any newer selection's revision.
type Change struct {
	Text      string
	PlainText bool
}
