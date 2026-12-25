package config

import "fmt"

// UseAISplitScenario is opt-in at nodes-only import. The generated resources
// remain ordinary editable rules. It does not change any running connection.
func UseAISplitScenario(p *Profile) error {
	scene := p.ActiveScenario()
	if scene == nil || len(p.Scenarios) != 1 || len(p.RuleSets) != 0 || scene.DefaultLineID == "" || scene.DefaultLineID == "direct" {
		return fmt.Errorf("AI 分流需要可用的代理线路和空白场景")
	}
	proxy := scene.DefaultLineID
	scene.Name = "AI 分流"
	scene.DefaultLineID = "direct"
	for _, rule := range AISplitServices() {
		line := "direct"
		if rule.DefaultProxy {
			line = proxy
		}
		id := documentID(p.ID, "rule", rule.Name)
		p.RuleSets = append(p.RuleSets, RuleSet{ID: id, Name: rule.Name, Type: RuleSetTypeManual, Enabled: true, Domains: rule.Domains})
		scene.Bindings = append(scene.Bindings, RuleBinding{RuleSetID: id, LineID: line})
	}
	return ValidateDocumentProfile(p)
}

// AIService describes a built-in group before any profile-specific overrides.
type AIService struct {
	Name         string
	DefaultProxy bool
	Domains      []string
}

// AISplitServices returns fresh slices so editable rules and previews use the same suffixes.
func AISplitServices() []AIService {
	return []AIService{
		{"OpenAI", false, []string{"openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com"}},
		{"Gemini", true, []string{"gemini.google.com", "aistudio.google.com", "generativelanguage.googleapis.com", "cloudcode-pa.googleapis.com", "daily-cloudcode-pa.googleapis.com", "antigravity.google", "antigravity.googleapis.com"}},
		{"Claude", true, []string{"claude.ai", "claude.com", "anthropic.com", "claudeusercontent.com"}},
	}
}
