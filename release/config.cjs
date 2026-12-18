// Shared semantic-release config for a Factorio mod, used by release/action.yml through --extends.
// Conventional commits pick the version and fill changelog.txt in the format the game parses; semantic-release-factorio
// sets info.json, zips the mod and uploads it to the mod portal; the zip is also attached to the GitHub release.
// The repository comes from the git remote, the branch from `branches`: the first one that exists on the remote.
// release/notes.cjs takes the notes from release-notes.txt, changes/ fragments or the commits, and adds the changes of
// the mod list.

const { types } = require("./types.cjs");

module.exports = {
  branches: ["main", "master"],
  plugins: [
    [
      "@semantic-release/commit-analyzer",
      {
        preset: "conventionalcommits",
        releaseRules: [
          { breaking: true, release: "major" },
          ...types.map(([type, , release]) => ({ type, release })),
        ],
      },
    ],
    [
      // wraps @semantic-release/release-notes-generator, which gets these options
      `${__dirname}/notes.cjs`,
      {
        preset: "conventionalcommits",
        writerOpts: {
          headerPartial:
            "---------------------------------------------------------------------------------------------------\n" +
            "Version: {{version}}\nDate: {{#if date}}{{date}}{{else}}????{{/if}}\n",
          footerPartial: "",
          commitPartial: "{{#if scope}}[{{scope}}] {{/if}}{{~subject}}",
          // A commit without a type (a merge commit with a BREAKING CHANGE footer) lands in a group without a title;
          // the game does not parse a category without a name, so such groups are left out. Breaking notes go to
          // Major Features.
          mainTemplate:
            "{{> header}}\n{{#if noteGroups}}\n  Major Features:\n{{#each noteGroups}}\n{{#each notes}}\n    - {{text}}\n{{/each}}\n{{/each}}\n{{/if}}\n{{#each commitGroups}}\n{{#if title}}\n  {{title}}:\n{{#each commits}}\n    - {{> commit root=@root}}\n{{/each}}\n{{/if}}\n{{/each}}",
        },
        presetConfig: {
          types: types.map(([type, section]) => ({ type, section })),
        },
      },
    ],
    // semantic-release-factorio with retries on network errors of the mod portal
    `${__dirname}/factorio.cjs`,
    [
      "@semantic-release/github",
      {
        assets: [{ path: "*_*.*.*.zip", label: "Packaged Mod" }],
      },
    ],
    [
      "@semantic-release/git",
      {
        assets: ["changelog.txt", "info.json", "release-notes.txt", "docs/save-changes.md"],
      },
    ],
  ],
};
