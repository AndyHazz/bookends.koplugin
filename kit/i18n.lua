-- kit/i18n.lua: bookends shim for bookshelf's lib/bookshelf_i18n (NOT synced).
-- The kit's strings go through bookends' own catalogue (xgettext picks them
-- up from kit/ at the PO regen).
return require("bookends_i18n")
