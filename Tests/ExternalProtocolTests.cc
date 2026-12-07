#include "../Sources/ExternalProtocol.h"
#include <cstdio>
#include <cstdlib>

static void Check(bool value,const char *message){
 printf("%s %s\n",value?"PASS":"FAIL",message);
 if(!value)std::exit(1);
}
int main(){
 using namespace TAExternalProtocol;
 for(auto url:{"https://example.test/page","HTTP://example.test/","about:blank","file:///tmp/own.html","chrome-extension://own/view.html","chrome-untrusted://page/","devtools://devtools/","data:text/html,hello","blob:https://example.test/id","javascript:void(0)","view-source:https://example.test/","taiga://newtab"})
  Check(Classify(url)==Destination::Browser,"browser-owned navigation never opens another application");
 for(auto url:{"tg://resolve?domain=telegram","mailto:qa@example.invalid","tel:+1234","zoommtg://example.test/","Taiga-QA+app.1:opaque"})
  Check(Classify(url)==Destination::Application,"valid application links leave browser navigation for native confirmation");
 for(auto url:{":empty","2bad:payload","bad scheme:payload","tg://name\nother"})
  Check(Classify(url)==Destination::Blocked,"invalid or control-bearing schemes never reach OS execution");
 Check(Classify(std::string("tg:")+std::string(16384,'a'))==Destination::Blocked,"oversized external payload is rejected");
 Check(Classify(std::string("data:text/plain,")+std::string(20000,'a'))==Destination::Browser,"normal large page data is not restricted by the external payload bound");
 Check(MayOffer(true,true,true,false,false),"an explicit click in the current main target can ask to open its application");
 Check(!MayOffer(false,true,true,false,false),"automatic redirect cannot open or prompt for an application");
 Check(!MayOffer(true,false,true,false,false),"a subframe cannot open an application");
 Check(!MayOffer(true,true,false,false,false),"a background tab cannot open an application");
 Check(!MayOffer(true,true,true,true,false),"closing targets cannot open an application");
 Check(!MayOffer(true,true,true,false,true),"an existing native sheet cannot be replaced or stacked");
}
