package folder_test

import (
	"testing"

	"github.com/hubloo/hubloo/internal/worksite/folder"
	"github.com/hubloo/hubloo/internal/worksite/worksitetest"
)

func TestContract(t *testing.T) {
	worksitetest.Run(t, func(*testing.T) worksitetest.Harness {
		return worksitetest.Harness{
			Provider: folder.New(),
			Folder:   func(t *testing.T) string { return t.TempDir() },
		}
	})
}
