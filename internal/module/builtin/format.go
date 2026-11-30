package builtin

import (
	"fmt"
	"math"
	"strconv"
	"time"
)

// The labels follow the French of the app, with a plain space before the units as the inspector
// sets them.

// percent writes a share from 0 to 1 as a whole percentage.
func percent(fraction float64) string {
	return strconv.Itoa(int(math.Round(clamp(fraction)*100))) + " %"
}

func clamp(fraction float64) float64 {
	return min(max(fraction, 0), 1)
}

// durationParts writes a duration as a value and its unit, to the minute past the first minute.
func durationParts(d time.Duration) (value, unit string) {
	switch {
	case d < time.Minute:
		return strconv.Itoa(int(d / time.Second)), "s"
	case d < time.Hour:
		return strconv.Itoa(int(d / time.Minute)), "min"
	default:
		hours, minutes := int(d/time.Hour), int(d%time.Hour/time.Minute)
		if minutes == 0 {
			return strconv.Itoa(hours), "h"
		}
		return fmt.Sprintf("%d h %02d", hours, minutes), ""
	}
}

// duration writes a duration to the minute past the first minute, such as 48 s or 12 min.
func duration(d time.Duration) string {
	value, unit := durationParts(d)
	if unit == "" {
		return value
	}
	return value + " " + unit
}

// elapsed writes a duration to the second below an hour, such as 1 min 12, for what runs now.
func elapsed(d time.Duration) string {
	if d < time.Minute || d >= time.Hour {
		return duration(d)
	}
	minutes, seconds := int(d/time.Minute), int(d%time.Minute/time.Second)
	if seconds == 0 {
		return fmt.Sprintf("%d min", minutes)
	}
	return fmt.Sprintf("%d min %02d", minutes, seconds)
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
// the machine reads its time zone; sending the time for the app to format would fix that.
func resetLabel(t time.Time) string {
	if t.IsZero() {
		return ""
	}
	t = t.Local()
	label := fmt.Sprintf("reset %s %d h", weekdays[t.Weekday()], t.Hour())
	if t.Minute() != 0 {
		label += fmt.Sprintf(" %02d", t.Minute())
	}
	return label
}
