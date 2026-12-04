// dmzip reads only the expected payload and its optional checksum.
package main

import (
	"archive/zip"
	"crypto/sha256"
	"fmt"
	"io"
	"os"
	"path"
	"regexp"
	"strings"
)

func run(action, dir string) error {
	archive, err := zip.OpenReader(path.Join(dir, "package"))
	if err != nil {
		return err
	}
	defer archive.Close()

	var member *zip.File
	kind := "bin"
	for _, f := range archive.File {
		iso := strings.HasSuffix(strings.ToLower(f.Name), ".iso")
		if !iso && path.Base(f.Name) != "DMInstall.bin" {
			continue
		}
		if member != nil {
			return fmt.Errorf("ZIP 中含有多个安装介质")
		}
		member = f
		if iso {
			kind = "iso"
		}
	}
	if member == nil {
		return fmt.Errorf("ZIP 中缺少安装介质")
	}
	if member.UncompressedSize64 > 1<<62 {
		return fmt.Errorf("异常的介质长度")
	}
	if action == "inspect" {
		fmt.Println(kind, member.UncompressedSize64)
		return nil
	}
	var checksum *zip.File
	for _, f := range archive.File {
		if strings.EqualFold(f.Name, member.Name+"_sha256.txt") {
			if checksum != nil || f.UncompressedSize64 > 8192 {
				return fmt.Errorf("异常的 SHA256 校验文件")
			}
			checksum = f
		}
	}
	in, err := member.Open()
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(path.Join(dir, "payload"), os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	digest := sha256.New()
	var dest io.Writer = out
	if checksum != nil {
		dest = io.MultiWriter(out, digest)
	}
	_, err = io.Copy(dest, in)
	closeErr := out.Close()
	if err != nil {
		return err
	}
	if closeErr != nil || checksum == nil {
		return closeErr
	}
	src, err := checksum.Open()
	if err != nil {
		return err
	}
	defer src.Close()
	data, err := io.ReadAll(io.LimitReader(src, 8193))
	if err != nil {
		return err
	}
	pattern := regexp.MustCompile(fmt.Sprintf(`(?i)\b%x\b`, digest.Sum(nil)))
	if len(data) > 8192 || !pattern.Match(data) {
		return fmt.Errorf("官方 ZIP 内的介质 SHA256 校验失败")
	}
	return nil
}

func main() {
	if len(os.Args) != 3 || (os.Args[1] != "inspect" && os.Args[1] != "extract") {
		fmt.Fprintln(os.Stderr, "usage: dmzip inspect|extract DIRECTORY")
		os.Exit(2)
	}
	if err := run(os.Args[1], os.Args[2]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
