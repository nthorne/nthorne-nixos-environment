_ :
{
  # Agent settings
  programs.antigravity-cli = {
    enable = true;
    skills = {
      "excel-toolkit" = ../copilot-cli/skills/excel-toolkit;
      "executing-plan" = ../copilot-cli/skills/executing-plan;
      "grill-me" = ../copilot-cli/skills/grill-me;
      "nixos-host" = ../copilot-cli/skills/nixos-host;
      "obsidian-vault" = ../copilot-cli/skills/obsidian-vault;
    };
  };
}
