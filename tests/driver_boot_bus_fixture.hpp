#pragma once
// Simulated register/ROM model shared by boot sequencing and dispatch tests.
#include "archer/rf_power.hpp"
#include "BoundFirmware.hpp"
#include <map>
#include <tuple>
#include <vector>
using Trace=std::vector<std::tuple<char,unsigned,unsigned,unsigned>>;
struct Bus:archer::RegisterBus {
 std::map<unsigned,unsigned> r{{0xfc,0x71},{0xf0,0x1000},{0x3f0,0x2200000},{0x1e0,0xc000000},{0x74,0x801004fd},{0,0xc29e},{0xcc,0x29},{0x18,0xabc00000}};
 std::map<unsigned,unsigned> x{{0x41,0},{0xfd,0x33},{0xfe,0x69},{0xe0,0},{0x90,0x90},{0x80,0xc6},{0x81,0xc6},{0x2d,0x30},{0x2e,0x30},{0xe1,0x52},{0xa1,0}};
 Trace trace;unsigned busy_reads=0,busy_remaining=0;bool bad_selector=false;unsigned sent=0;std::vector<std::vector<std::uint8_t>> packets;
 Bus(){r.insert({{0x7880,3},{0xb000,0x430},{0xb010,0x80000000},{0x8420,0x1000},{0x8d00,3},{0x9100,3},{0x904c,0x100}});}
 void send(const std::vector<std::uint8_t>& f){packets.push_back(f);++sent;trace.emplace_back('b',unsigned(f.size()),0,0);
  if((f[3]&63)==13)r[0x1e0]|=1;
  if(sent==driver_bound_firmware[0].count)r[0x1e0]&=~0x200u;
  if(sent==driver_bound_firmware[0].count+driver_bound_firmware[1].count){r[0x1e0]=0xc000022;r[0x84]|=0x300000;}
 }
 unsigned read(unsigned a,unsigned width)override{auto v=r[a];if(a==0x270&&busy_remaining){--busy_remaining;v|=0x80000000u;}trace.emplace_back('r',a,width,v);return v;}
 void write(unsigned a,unsigned width,unsigned v)override{
  trace.emplace_back('w',a,width,v);
  if(a==0x270){const auto offset=v&255,mask=(v>>16)&255;
   if(((v>>24)&3)==1)r[a]=0x1000000|(x[offset]<<8)|(bad_selector&&offset==0xfd?offset^1:offset);
   else{x[offset]=(x[offset]&~mask)|((v>>8)&mask);r[a]=v&0x7fffffff;}
  }else {const unsigned mask=width==1?255u:width==2?65535u:~0u;r[a]=(r[a]&~mask)|(v&mask);}
  if(a==0x88&&v==2&&r[0x1e0]==0xa20)r[0x1e0]|=2;
  if(a==0x270)busy_remaining=busy_reads;
 }
 void pause()override{trace.emplace_back('p',0,0,0);}
 void body(){r[0]|=0x20;r[0xcc]|=0x80;r[0x18]|=1;x[0xe0]|=0x80;x[0x2d]|=2;}
};

