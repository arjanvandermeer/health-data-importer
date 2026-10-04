# Standard Save Configuration action

Design reference: [issue 255 configuration screen](https://www.figma.com/design/prWLc8sp1mlUMG60eLuy6G?node-id=271-990).

The existing design update precedes this implementation. Save Configuration
(271:1013) and Test Connection (271:1011) both use the same untinted Liquid Glass
button variant, 361 points wide and 50 points high at the reference size.
The older tinted Save design at 144:444 is not the target.

The two actions share `OwnModelActionButton`, using the native iOS 26 glass style,
capsule shape, large control size, body typography and available row width.
The minimum height is 50 points; accessibility text can increase the height.
Labels allow two lines and scale only when necessary to avoid splitting a word
at the largest accessibility sizes; their full accessible names are preserved.
Native disabled appearance and the existing verified-connection requirement
remain intact. API-key storage, connection testing, consent and removal behavior
are unchanged. Other differences between the full Figma proposal and the
current configuration form are outside this button-only change.

The native regression checks matching action dimensions, the accessible Save
label and disabled-before-verification state, and retains a screenshot. Existing
consent, missing-credential and large-text tests remain in the full suite.
