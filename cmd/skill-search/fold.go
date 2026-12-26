package main

import (
	"strings"
	"unicode"
)

type foldedText struct {
	text            string
	insideExpansion map[int]bool
}

func fold(s string) foldedText {
	var b strings.Builder
	var inside map[int]bool
	for _, r := range s {
		expansion, ok := fullFold[r]
		if !ok {
			b.WriteRune(foldRune(r))
			continue
		}
		if inside == nil {
			inside = make(map[int]bool)
		}
		for i, c := range expansion {
			if i != 0 {
				inside[b.Len()] = true
			}
			b.WriteRune(foldRune(c))
		}
	}
	return foldedText{b.String(), inside}
}

func foldRune(r rune) rune {
	for {
		next := unicode.SimpleFold(r)
		if next <= r {
			return next
		}
		r = next
	}
}

func (s foldedText) contains(query string) bool {
	for start := 0; ; {
		i := strings.Index(s.text[start:], query)
		if i < 0 {
			return false
		}
		start += i
		if !s.insideExpansion[start] && !s.insideExpansion[start+len(query)] {
			return true
		}
		start++
	}
}

// 取自 https://www.unicode.org/Public/15.0.0/ucd/CaseFolding.txt 的 F 行，许可见 LICENSE-Unicode。
var fullFold = map[rune]string{
	'ß': "ss", 'İ': "i̇", 'ŉ': "ʼn", 'ǰ': "ǰ",
	'ΐ': "ΐ", 'ΰ': "ΰ", 'և': "եւ", 'ẖ': "ẖ",
	'ẗ': "ẗ", 'ẘ': "ẘ", 'ẙ': "ẙ", 'ẚ': "aʾ",
	'ẞ': "ss", 'ὐ': "ὐ", 'ὒ': "ὒ", 'ὔ': "ὔ",
	'ὖ': "ὖ", 'ᾀ': "ἀι", 'ᾁ': "ἁι", 'ᾂ': "ἂι",
	'ᾃ': "ἃι", 'ᾄ': "ἄι", 'ᾅ': "ἅι", 'ᾆ': "ἆι",
	'ᾇ': "ἇι", 'ᾈ': "ἀι", 'ᾉ': "ἁι", 'ᾊ': "ἂι",
	'ᾋ': "ἃι", 'ᾌ': "ἄι", 'ᾍ': "ἅι", 'ᾎ': "ἆι",
	'ᾏ': "ἇι", 'ᾐ': "ἠι", 'ᾑ': "ἡι", 'ᾒ': "ἢι",
	'ᾓ': "ἣι", 'ᾔ': "ἤι", 'ᾕ': "ἥι", 'ᾖ': "ἦι",
	'ᾗ': "ἧι", 'ᾘ': "ἠι", 'ᾙ': "ἡι", 'ᾚ': "ἢι",
	'ᾛ': "ἣι", 'ᾜ': "ἤι", 'ᾝ': "ἥι", 'ᾞ': "ἦι",
	'ᾟ': "ἧι", 'ᾠ': "ὠι", 'ᾡ': "ὡι", 'ᾢ': "ὢι",
	'ᾣ': "ὣι", 'ᾤ': "ὤι", 'ᾥ': "ὥι", 'ᾦ': "ὦι",
	'ᾧ': "ὧι", 'ᾨ': "ὠι", 'ᾩ': "ὡι", 'ᾪ': "ὢι",
	'ᾫ': "ὣι", 'ᾬ': "ὤι", 'ᾭ': "ὥι", 'ᾮ': "ὦι",
	'ᾯ': "ὧι", 'ᾲ': "ὰι", 'ᾳ': "αι", 'ᾴ': "άι",
	'ᾶ': "ᾶ", 'ᾷ': "ᾶι", 'ᾼ': "αι", 'ῂ': "ὴι",
	'ῃ': "ηι", 'ῄ': "ήι", 'ῆ': "ῆ", 'ῇ': "ῆι",
	'ῌ': "ηι", 'ῒ': "ῒ", 'ΐ': "ΐ", 'ῖ': "ῖ",
	'ῗ': "ῗ", 'ῢ': "ῢ", 'ΰ': "ΰ", 'ῤ': "ῤ",
	'ῦ': "ῦ", 'ῧ': "ῧ", 'ῲ': "ὼι", 'ῳ': "ωι",
	'ῴ': "ώι", 'ῶ': "ῶ", 'ῷ': "ῶι", 'ῼ': "ωι",
	'ﬀ': "ff", 'ﬁ': "fi", 'ﬂ': "fl", 'ﬃ': "ffi",
	'ﬄ': "ffl", 'ﬅ': "st", 'ﬆ': "st", 'ﬓ': "մն",
	'ﬔ': "մե", 'ﬕ': "մի", 'ﬖ': "վն", 'ﬗ': "մխ",
}
