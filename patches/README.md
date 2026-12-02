# patches

`reader_menu_order.patch` puts Yomu at the top of KOReader's Search menu. It changes `frontend/ui/elements/reader_menu_order.lua` of [KOReader](https://github.com/koreader/koreader), so it is licensed like KOReader under the GNU Affero General Public License v3.0 (https://github.com/koreader/koreader/blob/master/COPYING), not under the MIT license of the rest of this repository.

Apply it to a KOReader source checkout with `git -C /path/to/koreader apply /path/to/reader-for-japanese/patches/reader_menu_order.patch`. `scripts/build-apk.sh` applies it for you.
