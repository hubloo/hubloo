package launchd

import (
	"bytes"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"maps"
	"path/filepath"
	"slices"

	"github.com/hubloo/hubloo/internal/install"
)

// ErrMalformed is returned for a definition that is not the property list of a job.
var ErrMalformed = errors.New("MALFORMED_DEFINITION")

const header = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
`

// encode writes the property list of job: launchd runs it at load and again whenever it exits,
// with its stdout and stderr appended to its log.
func encode(job install.Job) ([]byte, error) {
	if job.Label == "" || !filepath.IsAbs(job.Program) || !filepath.IsAbs(job.LogPath) {
		return nil, fmt.Errorf("a job needs a label, and absolute paths to its program and its log: %w", ErrMalformed)
	}
	var b bytes.Buffer
	b.WriteString(header)
	key(&b, 1, "Label")
	str(&b, 1, job.Label)
	key(&b, 1, "ProgramArguments")
	b.WriteString("\t<array>\n")
	for _, argument := range append([]string{job.Program}, job.Arguments...) {
		str(&b, 2, argument)
	}
	b.WriteString("\t</array>\n")
	if len(job.Environment) > 0 {
		key(&b, 1, "EnvironmentVariables")
		b.WriteString("\t<dict>\n")
		for _, name := range slices.Sorted(maps.Keys(job.Environment)) {
			key(&b, 2, name)
			str(&b, 2, job.Environment[name])
		}
		b.WriteString("\t</dict>\n")
	}
	key(&b, 1, "StandardOutPath")
	str(&b, 1, job.LogPath)
	key(&b, 1, "StandardErrorPath")
	str(&b, 1, job.LogPath)
	key(&b, 1, "RunAtLoad")
	b.WriteString("\t<true/>\n")
	key(&b, 1, "KeepAlive")
	b.WriteString("\t<true/>\n")
	b.WriteString("</dict>\n</plist>\n")
	return b.Bytes(), nil
}

func key(b *bytes.Buffer, depth int, name string) {
	element(b, depth, "key", name)
}

func str(b *bytes.Buffer, depth int, value string) {
	element(b, depth, "string", value)
}

func element(b *bytes.Buffer, depth int, name, text string) {
	for range depth {
		b.WriteByte('\t')
	}
	b.WriteString("<" + name + ">")
	// Writing to a bytes.Buffer never fails.
	_ = xml.EscapeText(b, []byte(text))
	b.WriteString("</" + name + ">\n")
}

// decode reads the job of a property list encode wrote, or of any job whose arguments, environment
// and log are strings.
func decode(data []byte) (install.Job, error) {
	d := xml.NewDecoder(bytes.NewReader(data))
	var root any
	for {
		tok, err := d.Token()
		if errors.Is(err, io.EOF) {
			break
		}
		if err != nil {
			return install.Job{}, fmt.Errorf("parse the property list: %w", ErrMalformed)
		}
		if start, ok := tok.(xml.StartElement); ok && start.Name.Local == "dict" {
			if root, err = value(d, start); err != nil {
				return install.Job{}, err
			}
			break
		}
	}
	top, ok := root.(map[string]any)
	if !ok {
		return install.Job{}, fmt.Errorf("no dictionary in the property list: %w", ErrMalformed)
	}
	job := install.Job{Environment: map[string]string{}}
	job.Label, _ = top["Label"].(string)
	arguments, _ := top["ProgramArguments"].([]any)
	for _, argument := range arguments {
		text, ok := argument.(string)
		if !ok {
			return install.Job{}, fmt.Errorf("an argument is not a string: %w", ErrMalformed)
		}
		job.Arguments = append(job.Arguments, text)
	}
	if program, ok := top["Program"].(string); ok {
		job.Program = program
		if len(job.Arguments) > 0 {
			job.Arguments = job.Arguments[1:]
		}
	} else if len(job.Arguments) > 0 {
		job.Program, job.Arguments = job.Arguments[0], job.Arguments[1:]
	}
	env, _ := top["EnvironmentVariables"].(map[string]any)
	for name, v := range env {
		text, ok := v.(string)
		if !ok {
			return install.Job{}, fmt.Errorf("the variable %s is not a string: %w", name, ErrMalformed)
		}
		job.Environment[name] = text
	}
	job.LogPath, _ = top["StandardErrorPath"].(string)
	if job.Label == "" || job.Program == "" {
		return install.Job{}, fmt.Errorf("a job without a label or a program: %w", ErrMalformed)
	}
	return job, nil
}

// value reads the value start opens: a dict as a map, an array as a slice, a string or a key as a
// string, true and false as a bool, anything else as its text.
func value(d *xml.Decoder, start xml.StartElement) (any, error) {
	switch start.Name.Local {
	case "dict":
		dict := map[string]any{}
		var name string
		haveName := false
		err := children(d, func(child xml.StartElement) error {
			v, err := value(d, child)
			if err != nil {
				return err
			}
			if child.Name.Local == "key" {
				name, haveName = v.(string), true
				return nil
			}
			if !haveName {
				return fmt.Errorf("a value without a key: %w", ErrMalformed)
			}
			dict[name], haveName = v, false
			return nil
		})
		return dict, err
	case "array":
		var array []any
		err := children(d, func(child xml.StartElement) error {
			v, err := value(d, child)
			array = append(array, v)
			return err
		})
		return array, err
	case "true", "false":
		if err := d.Skip(); err != nil {
			return nil, fmt.Errorf("parse the property list: %w", ErrMalformed)
		}
		return start.Name.Local == "true", nil
	default:
		var text string
		if err := d.DecodeElement(&text, &start); err != nil {
			return nil, fmt.Errorf("parse the property list: %w", ErrMalformed)
		}
		return text, nil
	}
}

// children calls each for every element inside the one just opened, until it closes.
func children(d *xml.Decoder, each func(xml.StartElement) error) error {
	for {
		tok, err := d.Token()
		if err != nil {
			return fmt.Errorf("parse the property list: %w", ErrMalformed)
		}
		switch t := tok.(type) {
		case xml.StartElement:
			if err := each(t); err != nil {
				return err
			}
		case xml.EndElement:
			return nil
		}
	}
}
