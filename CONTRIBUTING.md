# Contributing to FastScreen

Bug reports, fixes and new features are welcome. For anything bigger than a bug fix, open an issue first so we can agree on the approach before you write the code.

## Before you open a pull request

- Run the RFBKit tests: `cd Packages/RFBKit && swift test`.
- Try the change in the app, against a Mac or the test servers described in the README.
- Keep each commit to one change, with a message in the [Conventional Commits](https://www.conventionalcommits.org) style the history already uses.
- Add new text the user sees in both English and Brazilian Portuguese, in `App/Resources/Localizable.xcstrings`.

## Licensing your contribution

FastScreen is licensed under the GPL-3.0, and Eduardo Borges publishes the App Store version. The Free Software Foundation considers the App Store's terms incompatible with the GPL, so the GPL alone doesn't let Eduardo ship code that someone else wrote.

When you open a pull request, you agree that:

1. your contribution is licensed under the GPL-3.0, like the rest of the project, and
2. you also give Eduardo Borges permission to distribute it as part of FastScreen on the App Store, under Apple's terms.

If you don't agree, say so in the pull request before it's merged.
