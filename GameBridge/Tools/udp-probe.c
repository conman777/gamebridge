#include <winsock2.h>
#include <stdio.h>
int main(void) {
 WSADATA w; int r=WSAStartup(MAKEWORD(2,2),&w); if(r){printf("startup_error=%d\n",r);return 1;}
 SOCKET s=socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP); if(s==INVALID_SOCKET){printf("socket_error=%d\n",WSAGetLastError());return 2;}
 DWORD timeout=4000; setsockopt(s,SOL_SOCKET,SO_RCVTIMEO,(const char*)&timeout,sizeof(timeout));
 struct sockaddr_in a={0};a.sin_family=AF_INET;a.sin_port=htons(53);a.sin_addr.s_addr=inet_addr("1.1.1.1");
 const unsigned char q[]={0x47,0x42,1,0,0,1,0,0,0,0,0,0,7,'e','x','a','m','p','l','e',3,'c','o','m',0,0,1,0,1};
 r=sendto(s,(const char*)q,sizeof(q),0,(struct sockaddr*)&a,sizeof(a));printf("sent=%d error=%d\n",r,r<0?WSAGetLastError():0);
 unsigned char buf[2048];r=recv(s,(char*)buf,sizeof(buf),0);int ok=r>=12&&buf[0]==0x47&&buf[1]==0x42&&(buf[2]&0x80);printf("received=%d error=%d matched_dns_response=%d\n",r,r<0?WSAGetLastError():0,ok);
 closesocket(s);WSACleanup();return ok?0:3;
}
