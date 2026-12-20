## README excerpt
# Cuttle

Hides personal details in what you paste into AI chats, and puts them back when you copy the answer.

## The round trip

**The paste banner.** After each masked paste, a pill appears at the top centre of the screen: 3 values masked, with Undo. Hover over it to see what was replaced and click Never mask on anything that shouldn't have been. Undo swaps the masked paste for the original. The banner goes away after five seconds, or stays while you hover.

**Unmask on copy.** Tokens are stable within a session: the same value always gets the same token. When you copy a reply containing those tokens, the clipboard quietly gets the real values back. This works in the ChatGPT and Claude desktop apps as well as in browser tabs.

## Settings

- General: unmask on copy, restoring the clipboard, launch at login, update checks.
- Apps & Sites: everywhere Cuttle masks. Browsers lists each installed browser with Listed websites or All websites.
- Masking: names, emails, phones, addresses, birthdays, user IDs, payment cards, IP addresses, secrets.
- Terms: Never mask and Always mask lists for your company name, internal hostnames, client names.
- Advanced: understanding code and logs, keeping email domains, the two shortcuts.

## What gets masked

Kind	Token	How
Names	NAME	Field keys and parent objects, Apple NLTagger, and other mentions of any name already found
Passwords, keys, tokens	SECRET	Field keys, Authorization headers, and known formats (Stripe, GitHub, Slack, JWTs)
Cards	CARD	Regex + Luhn, field keys
Orgs, places	ORG, PLACE	NLTagger. Off by default because it's noisy

## Limitations

Firefox (and Zen, LibreWolf) can't report the tab URL. Undo relies on the target app's own ⌘Z. Field masking needs a key.

Made by {{NAME:Ivo Marchetti}} (@{{USER:imarchetti}}).
