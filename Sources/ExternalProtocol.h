#pragma once
#include <string>
#include <string_view>

namespace TAExternalProtocol {
enum class Destination { Browser, Application, Blocked };

inline Destination Classify(std::string_view url) {
 const auto colon=url.find(':');
 if(colon==std::string_view::npos)return Destination::Browser;
 if(colon==0||colon>64)return Destination::Blocked;
 std::string scheme;
 for(size_t i=0;i<colon;++i){
  unsigned char c=url[i];
  if(c>='A'&&c<='Z')c+='a'-'A';
  const bool letter=c>='a'&&c<='z';
  if(!letter&&(i==0||!((c>='0'&&c<='9')||c=='+'||c=='-'||c=='.')))return Destination::Blocked;
  scheme.push_back(c);
 }
 for(auto owned:{"http","https","file","about","blob","data","javascript","chrome","chrome-extension","chrome-untrusted","chrome-search","chrome-error","chrome-native","devtools","view-source","taiga"})
  if(scheme==owned)return Destination::Browser;
 if(url.size()>16*1024)return Destination::Blocked;
 for(unsigned char c:url)if(c<32||c==127)return Destination::Blocked;
 return Destination::Application;
}

inline bool MayOffer(bool userGesture,bool mainFrame,bool currentTarget,bool closing,bool sheetOpen) {
 return userGesture&&mainFrame&&currentTarget&&!closing&&!sheetOpen;
}
}
