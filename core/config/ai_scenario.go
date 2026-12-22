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
	for _, rule := range []struct {
		name, line string
		domains    []string
	}{
		{"OpenAI", "direct", []string{"openai.com", "chatgpt.com", "oaistatic.com", "oaiusercontent.com"}},
		{"Gemini", proxy, []string{"gemini.google.com", "aistudio.google.com", "generativelanguage.googleapis.com", "cloudcode-pa.googleapis.com", "daily-cloudcode-pa.googleapis.com", "antigravity.google", "antigravity.googleapis.com"}},
		{"Claude", proxy, []string{"claude.ai", "claude.com", "anthropic.com", "claudeusercontent.com"}},
	} {
		id := documentID(p.ID, "rule", rule.name)
		p.RuleSets = append(p.RuleSets, RuleSet{ID: id, Name: rule.name, Type: RuleSetTypeManual, Enabled: true, Domains: rule.domains})
		scene.Bindings = append(scene.Bindings, RuleBinding{RuleSetID: id, LineID: rule.line})
	}
	return ValidateDocumentProfile(p)
}
