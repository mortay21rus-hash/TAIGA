#include "../Sources/PrivacyLinks.h"
#include <cassert>

int main() {
 using TAPrivacy::CleanLink;
 assert(CleanLink("https://youtu.be/fixtureID01?si=sent", "youtu.be") == "https://youtu.be/fixtureID01");
 assert(CleanLink("https://m.youtube.com/watch?v=abc&si=X&list=z&t=33#t=1", "m.youtube.com") ==
        "https://m.youtube.com/watch?v=abc&list=z&t=33#t=1");
 assert(!CleanLink("https://notyoutube.com/?si=stay", "notyoutube.com"));
 assert(!CleanLink("https://a.test/#x?utm_source=stay", "a.test"));
 assert(CleanLink("https://a.test/?x=1+2&x=%2f&%67clid=1&UTM_Source=&si=stay#z", "a.test") ==
        "https://a.test/?x=1+2&x=%2f&si=stay#z");
 assert(!CleanLink("https://a.test/?fbclid=1&X-Amz-Signature=abc", "a.test"));
 assert(!CleanLink("https://a.test/?code=1&utm_source=bank&state=x", "a.test"));
 assert(!CleanLink("https://ya.ru/project/browser/error3/index_pp_bro_dencoder?utm_term=x", "ya.ru"));
 assert(!CleanLink("https://a.test/?url=https://a.test/%3Ffbclid%3D1", "a.test"));
}
