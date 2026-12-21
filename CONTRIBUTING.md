# Contributing to Manic EMU

First off, thank you for considering contributing to **Manic EMU**!  
This project is built by a passionate community, and we welcome contributions that improve the emulator, documentation, and user experience.

---

## 📋 Code of Conduct
By participating, you are expected to uphold our [Code of Conduct](CODE_OF_CONDUCT.md).  
Please be respectful and constructive in all interactions.

---

## 🚀 Ways to Contribute
You can contribute in several ways:
- Reporting bugs and crashes
- Suggesting new features or improvements
- Improving documentation and translations
- Submitting patches or pull requests
- Testing builds and providing feedback

---

## 🐞 Reporting Issues
- Use the [GitHub Issues](../../issues) page to report bugs or request features.
- Before opening a new issue, check if it already exists.
- Include as much detail as possible: device, iOS version, emulator core, game/ROM, and steps to reproduce.

---

## 🔧 Development Setup
Follow the [build steps](README.md#build-steps) for Git LFS, recursive
submodules, Swift packages, and signing. Start with the scheme for the device
you plan to support. Check the [repository layout](README.md#repository-layout)
before editing a core, a shared feature, or a platform-specific screen.

- Follow the surrounding UIKit or SwiftUI patterns. Use short English comments
  to explain intent or non-obvious behavior.
- For new files, verify target membership and the relevant build phases. Check
  availability and fallback behavior on older supported systems.
- Add new UI strings to the English localization of the affected app first.
  The main app uses R.swift, and the watch app uses `String(localized:)`.
  Keep translation changes separate from unrelated feature work.
- Edit source assets in `System.core/`. Keep generated archives, local signing
  changes, and temporary package overrides out of the patch.
- Describe the affected scheme, device, OS, and checks performed in the PR.
  Call out any device behavior you could not verify.

---

## 📝 Pull Request Guidelines
- Fork the repo and create a new branch (`feature/your-feature-name` or `fix/your-bug-name`).
- Keep PRs focused and avoid bundling unrelated changes.
- Ensure your code compiles and passes existing tests (if applicable).
- Add or update documentation if your changes affect user-facing behavior.
- Reference related issue numbers in your PR description.
- Use clear commit messages (see below).

---

## 💬 Commit Message Conventions
We follow a simplified convention for commit messages:

- `fix:` for bug fixes  
- `feat:` for new features  
- `docs:` for documentation changes  
- `chore:` for maintenance tasks  
- `refactor:` for code structure changes without functional impact  

Example:  
```feat: add joystick deadzone setting for N64 core```

---

## 📦 Licensing
By contributing to Manic EMU, you agree that your contributions will be licensed under the same license as the project (AGPL-3.0).  
Please make sure that any code you submit is your own or compatible with the project’s license.

---

## 🤝 Getting Help
- Join our [Discord community](https://discord.gg/qsaTHzknAZ) for discussion and support.  
- Check the [README](README.md) for build/setup details.  
- If in doubt, open a draft PR or discussion — we’ll be glad to guide you.

---

Thanks again for helping make Manic EMU better!