package builtin

import (
	"fmt"
	"math"
	"strconv"
	"time"
)

// The labels follow the French of the app, with a plain space before the units as the inspector
// sets them. A percentage is never written here: the views send the fraction and the app formats
// it.

// clamp keeps a share between 0 and 1; NaN, which min and max let through, reads as 0.
func clamp(fraction float64) float64 {
	if math.IsNaN(fraction) {
		return 0
	}
	return min(max(fraction, 0), 1)
}

// The durations are written to the minute, never to the second: every change of a view is a
// durable event, and a running agent or check would otherwise journal one each second. Under a
// minute, nothing is written.

// durationParts writes a duration as a value and its unit; ok is false under a minute.
func durationParts(d time.Duration) (value, unit string, ok bool) {
	switch {
	case d < time.Minute:
		return "", "", false
	case d < time.Hour:
		return strconv.Itoa(int(d / time.Minute)), "min", true
	default:
		hours, minutes := int(d/time.Hour), int(d%time.Hour/time.Minute)
		if minutes == 0 {
			return strconv.Itoa(hours), "h", true
		}
		return fmt.Sprintf("%d h %02d", hours, minutes), "", true
	}
}

// duration writes a duration such as 12 min or 1 h 05; empty under a minute.
func duration(d time.Duration) string {
	value, unit, _ := durationParts(d)
	if unit == "" {
		return value
	}
	return value + " " + unit
}

// age writes how long ago something happened, as short as in the sidebar: 2m, 3h, 4j.
func age(now, t time.Time) string {
	d := now.Sub(t)
	switch {
	case d < time.Hour:
		return strconv.Itoa(max(int(d/time.Minute), 1)) + "m"
	case d < 24*time.Hour:
		return strconv.Itoa(int(d/time.Hour)) + "h"
	default:
		return strconv.Itoa(int(d/(24*time.Hour))) + "j"
	}
}

var weekdays = [...]string{"dim.", "lun.", "mar.", "mer.", "jeu.", "ven.", "sam."}

// resetLabel writes when a limit resets, such as reset lun. 9 h, in the local time of the
// machine: the times the executors report are in UTC. The view carries text, so a user away from
// the machine reads its time zone; sending the time for the app to format would fix that. The time
// rounds to the nearest minute: a reset at 22:59:59.9 reads 23 h.
func resetLabel(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	t = t.Round(time.Minute).Local()
	label := fmt.Sprintf("reset %s %d h", weekdays[t.Weekday()], t.Hour())
	if t.Minute() != 0 {
		label += fmt.Sprintf(" %02d", t.Minute())
	}
	return label
}
