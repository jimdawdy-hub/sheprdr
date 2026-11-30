package session

type Kind string

const (
	X11     Kind = "x11"
	Wayland Kind = "wayland"
)

func (kind Kind) Valid() bool { return kind == X11 || kind == Wayland }

func ValidID(id string) bool {
	if len(id) == 0 || len(id) > 32 {
		return false
	}
	for _, character := range id {
		if !(character >= '0' && character <= '9' ||
			character >= 'A' && character <= 'Z' ||
			character >= 'a' && character <= 'z' || character == '-' || character == '_') {
			return false
		}
	}
	return true
}
